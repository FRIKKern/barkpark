defmodule BarkparkWeb.SamlFixtures do
  @moduledoc false

  alias Barkpark.Sso.Saml
  alias Barkpark.Tenancy

  def idp do
    key = X509.PrivateKey.new_rsa(2048)
    cert = X509.Certificate.self_signed(key, "/CN=Test IdP")
    %{key: key, cert_pem: X509.Certificate.to_pem(cert), cert_der: X509.Certificate.to_der(cert)}
  end

  def authn_request_id(redirect_url) do
    redirect_url
    |> URI.parse()
    |> Map.fetch!(:query)
    |> URI.decode_query()
    |> request_id()
  end

  def request_id(%{"SAMLEncoding" => encoding, "SAMLRequest" => request}) do
    xml = :esaml_binding.decode_response(encoding, request)
    {:xmlObj, :string, id} = :xmerl_xpath.string(~c"string(@ID)", xml)
    to_string(id)
  end

  def signed_response(slug, email, key, cert_der, opts \\ []) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)
    death = now |> DateTime.add(300) |> DateTime.to_iso8601()
    nbf = now |> DateTime.add(-60) |> DateTime.to_iso8601()
    name_id = Keyword.get(opts, :name_id, email)

    in_response_to =
      case opts[:in_response_to] do
        nil -> ""
        id -> ~s( InResponseTo="#{id}")
      end

    attributes =
      if name_id == email do
        ""
      else
        """
        <saml:AttributeStatement>
          <saml:Attribute Name="email"><saml:AttributeValue>#{email}</saml:AttributeValue></saml:Attribute>
        </saml:AttributeStatement>
        """
      end

    authn =
      case Keyword.get(opts, :session_index) do
        nil ->
          ""

        idx ->
          ~s(<saml:AuthnStatement AuthnInstant="#{DateTime.to_iso8601(now)}" SessionIndex="#{idx}"/>)
      end

    xml = """
    <saml:Assertion xmlns:saml="urn:oasis:names:tc:SAML:2.0:assertion" Version="2.0" ID="_a1" IssueInstant="#{DateTime.to_iso8601(now)}">
      <saml:Issuer>https://idp.example.com/entity</saml:Issuer>
      <saml:Subject>
        <saml:NameID>#{name_id}</saml:NameID>
        <saml:SubjectConfirmation Method="urn:oasis:names:tc:SAML:2.0:cm:bearer">
          <saml:SubjectConfirmationData Recipient="#{Saml.acs_uri(slug)}" NotOnOrAfter="#{death}"#{in_response_to}/>
        </saml:SubjectConfirmation>
      </saml:Subject>
      <saml:Conditions NotBefore="#{nbf}" NotOnOrAfter="#{death}">
        <saml:AudienceRestriction><saml:Audience>#{Saml.entity_id(slug)}</saml:Audience></saml:AudienceRestriction>
      </saml:Conditions>
      #{authn}
      #{attributes}
    </saml:Assertion>
    """

    {elem, _} = :xmerl_scan.string(to_charlist(xml), namespace_conformant: true)
    signed = :xmerl_dsig.sign(elem, key, cert_der)

    assertion =
      :xmerl.export([signed], :xmerl_xml)
      |> to_string()
      |> String.replace(~r/^<\?xml[^>]*\?>/, "")

    resp = """
    <samlp:Response xmlns:samlp="urn:oasis:names:tc:SAML:2.0:protocol">
      <samlp:Status><samlp:StatusCode Value="urn:oasis:names:tc:SAML:2.0:status:Success"/></samlp:Status>
      #{assertion}
    </samlp:Response>
    """

    Base.encode64(resp)
  end

  def setup_connection(slug, cert_pem, extra \\ %{}) do
    {:ok, org} = Tenancy.create_organization(%{slug: slug, name: "SAML Ctrl"})
    {:ok, ws} = Tenancy.create_workspace(%{slug: slug <> "-ws", name: "WS"})
    {:ok, ws} = Tenancy.assign_workspace_to_organization(ws, org.id)

    {:ok, _} =
      Saml.create_connection(
        Map.merge(
          %{
            organization_id: org.id,
            idp_entity_id: "https://idp.example.com/entity",
            idp_sso_url: "https://idp.example.com/sso",
            idp_cert_pem: cert_pem
          },
          extra
        )
      )

    {org, ws}
  end
end
