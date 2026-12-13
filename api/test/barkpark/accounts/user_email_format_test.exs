defmodule Barkpark.Accounts.UserEmailFormatTest do
  @moduledoc """
  `User.registration_changeset/2` accepts only an email a reader sees in full:
  no separator, control or format character anywhere in it, and only valid
  UTF-8. `Barkpark.Auth.LoginTicket` mirrors the same format
  (`Barkpark.Auth.LoginTicketEmailFormatLockTest`).
  """
  use Barkpark.DataCase, async: true

  alias Barkpark.Accounts
  alias Barkpark.Accounts.User

  @password "correct-horse-battery-staple"

  defp cp(codepoint), do: <<codepoint::utf8>>

  defp changeset(email),
    do: User.registration_changeset(%User{}, %{email: email, password: @password})

  defp email_error?(cs), do: Keyword.has_key?(cs.errors, :email)

  @base "someone@example.com"

  defp refused do
    [
      {:trailing_2003, @base <> cp(0x2003)},
      {:trailing_00a0, @base <> cp(0x00A0)},
      {:trailing_3000, @base <> cp(0x3000)},
      {:trailing_0085, @base <> cp(0x0085)},
      {:trailing_2028, @base <> cp(0x2028)},
      {:leading_00a0, cp(0x00A0) <> @base},
      {:inner_2003, "some" <> cp(0x2003) <> "one@example.com"},
      {:inner_200b, "some" <> cp(0x200B) <> "one@example.com"},
      {:trailing_feff, @base <> cp(0xFEFF)},
      {:control_07, "some\aone@example.com"},
      {:control_7f, "some" <> <<0x7F>> <> "one@example.com"},
      {:ascii_space, "some one@example.com"},
      {:ascii_tab, @base <> "\t"},
      {:not_utf8, <<0xFF>> <> @base}
    ]
  end

  test "an email with a character a reader cannot see is refused" do
    accepted = for {name, email} <- refused(), not email_error?(changeset(email)), do: name
    assert accepted == [], "accepted: #{inspect(accepted)}"
  end

  test "the refusal is the format error" do
    cs = changeset(@base <> cp(0x2003))
    assert {"must have the @ sign and no spaces", _} = cs.errors[:email]
  end

  test "an ordinary email is accepted (control)" do
    cs = changeset("Someone@Example.com")
    assert cs.valid?, inspect(cs.errors)
    assert Ecto.Changeset.get_change(cs, :email) == "someone@example.com"
  end

  test "an email with non-ASCII letters is still accepted" do
    assert changeset("åse@eksempel.no").valid?
  end

  test "register_user refuses the email and stores nothing" do
    email = "stored-#{System.unique_integer([:positive])}@example.com" <> cp(0x00A0)
    assert {:error, cs} = Accounts.register_user(%{email: email, password: @password})
    assert email_error?(cs)
    assert Accounts.get_user_by_email(email) == nil
  end
end
