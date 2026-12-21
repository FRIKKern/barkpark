defmodule Barkpark.Content.ClientFieldChecks do
  @moduledoc """
  The per-field checks the mutate door (and the document block ops door) run
  as the last step before the writer, in order:

    1. `Barkpark.Content.ReadOnlyFields` — a `readOnly` field is not changed.
    2. `Barkpark.Content.PortableTextStrings` — a Portable Text field is not
       set to a string.
    3. `Barkpark.Content.AgilityPage` checks the field list, values and bindings.

  Each one decides for itself which callers it applies to, and reads `base`
  (a row, a content map, or a zero-arity function returning one) only when
  it has a field in question. The first refusal is returned.
  """

  alias Barkpark.Content.AgilityPage
  alias Barkpark.Content.PortableTextStrings
  alias Barkpark.Content.ReadOnlyFields

  @spec check(String.t() | nil, term(), map(), String.t(), keyword()) :: :ok | {:error, term()}
  def check(type, base, merged, dataset, opts) do
    with :ok <- ReadOnlyFields.check(type, base, merged, dataset, opts),
         :ok <- PortableTextStrings.check(type, base, merged, dataset, opts),
         do: AgilityPage.check(type, base, merged, opts)
  end
end
