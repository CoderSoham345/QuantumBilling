defmodule QuantumBilling.Tax.RateSource do
  @moduledoc """
  Behaviour for optional external or local VAT rate lookups.

  Invoicing remains local by default using `QuantumBilling.Tax.PresetRateSource`;
  no hosted service call is required.
  """

  @callback fetch_rates(country_code :: String.t()) ::
              {:ok, [map()]} | {:error, term()}
end

defmodule QuantumBilling.Tax.PresetRateSource do
  @moduledoc """
  Default offline/local rate source backed by verified statutory presets in `QuantumBilling.Tax`.
  """

  @behaviour QuantumBilling.Tax.RateSource

  alias QuantumBilling.Tax

  @impl true
  def fetch_rates(country_code) when is_binary(country_code) do
    code = country_code |> String.trim() |> String.upcase()
    {:ok, Tax.presets_for_country(code)}
  end
end
