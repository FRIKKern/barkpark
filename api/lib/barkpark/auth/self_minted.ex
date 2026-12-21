defmodule Barkpark.Auth.SelfMinted do
  @moduledoc """
  `api_tokens.self_minted`: whether a token's owner user minted it for itself.

  The value is set once, when the row is written, from server-side ids only
  (the login-session user, a bearer's own row), never from a request body, and
  `ApiToken.changeset/2` never casts it. It is true only when a user minted the
  token for that same user, through a credential that was itself that user's
  own:

    * the login-session PAT mint: `:minted_by_user_id` is the session user;
    * an app-token mint for the bearer's own owner user, by a bearer that is
      itself self-minted (`minted_by/1`);
    * a rotation, when both the predecessor and the rotating token are
      self-minted (`successor?/2`);
    * a phone-app pairing collect (`Barkpark.Auth.AppPairings`): the user who
      approved the code in Studio, from their own login session, is both owner
      and minter.

  Everything else is false: a mint by an operator or a workspace admin, a mint
  by a token someone else minted for its owner, a row from before the column,
  and every row a workspace bundle import writes
  (`Barkpark.Tenancy.WorkspaceBundle.LocalOnly`).
  """

  alias Barkpark.Auth.ApiToken

  @doc """
  The empty row a mint starts from, carrying its `self_minted` value: true when
  the `:owner_user_id` and `:minted_by_user_id` options name the same user.
  """
  @spec base(keyword()) :: ApiToken.t()
  def base(opts) do
    owner = Keyword.get(opts, :owner_user_id)
    %ApiToken{self_minted: is_binary(owner) and Keyword.get(opts, :minted_by_user_id) == owner}
  end

  @doc """
  The `:minted_by_user_id` a bearer passes when it mints: its owner user, but
  only when the bearer is itself self-minted. A token someone else minted for a
  user cannot mint that user a self-minted token.
  """
  @spec minted_by(ApiToken.t() | term()) :: binary() | nil
  def minted_by(%ApiToken{self_minted: true, owner_user_id: uid}) when is_binary(uid), do: uid
  def minted_by(_bearer), do: nil

  @doc """
  A rotation successor's value: true only when the predecessor is self-minted
  and the rotating token is a self-minted token of the same owner user.
  """
  @spec successor?(ApiToken.t(), ApiToken.t() | term()) :: boolean()
  def successor?(%ApiToken{self_minted: true, owner_user_id: uid}, actor) when is_binary(uid),
    do: minted_by(actor) == uid

  def successor?(_old, _actor), do: false
end
