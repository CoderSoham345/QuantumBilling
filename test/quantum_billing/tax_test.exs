defmodule QuantumBilling.TaxTest do
  use ExUnit.Case, async: true

  alias QuantumBilling.Tax
  alias QuantumBilling.Tax.PresetRateSource

  test "verifies standard and reduced rates across DE, BE, ES, FR, IE, IT, and NL" do
    assert [%{bps: 1900, effective_from: ~D[2021-01-01]}, %{bps: 700}] =
             Tax.presets_for_country("DE")

    assert [%{bps: 2100}, %{bps: 1200}, %{bps: 600}] = Tax.presets_for_country("BE")
    assert [%{bps: 2100}, %{bps: 1000}, %{bps: 400}] = Tax.presets_for_country("ES")
    assert [%{bps: 2000}, %{bps: 1000}, %{bps: 550}, %{bps: 210}] = Tax.presets_for_country("FR")

    ie_bps = Enum.map(Tax.presets_for_country("IE"), & &1.bps)
    assert ie_bps == [2300, 1350, 900, 480, 0]

    assert [%{bps: 2200}, %{bps: 1000}, %{bps: 500}, %{bps: 400}] = Tax.presets_for_country("IT")

    assert [
             %{bps: 2100, effective_from: ~D[2012-10-01]},
             %{bps: 900, effective_from: ~D[2019-01-01]}
           ] =
             Tax.presets_for_country("NL")
  end

  test "local PresetRateSource resolves locally without network calls" do
    assert {:ok, rates} = PresetRateSource.fetch_rates("IE")
    assert Enum.any?(rates, &(&1.bps == 900))
  end
end
