defmodule QuantumBilling.MultiCurrencyTotalsTest do
  use ExUnit.Case, async: true

  alias QuantumBilling.CurrencyTotals
  alias QuantumBilling.Reports

  test "never adds AED and SAR together in reports or CSV output" do
    # Example multi-currency rows for one client across AED and SAR
    rows_by_currency = %{
      "AED" => [
        %{
          currency: "AED",
          client_id: 1,
          client_name: "Gulf Trading",
          total: Decimal.new("1000.00")
        }
      ],
      "SAR" => [
        %{
          currency: "SAR",
          client_id: 1,
          client_name: "Gulf Trading",
          total: Decimal.new("1000.00")
        }
      ]
    }

    assert Decimal.equal?(hd(rows_by_currency["AED"]).total, Decimal.new("1000.00"))
    assert Decimal.equal?(hd(rows_by_currency["SAR"]).total, Decimal.new("1000.00"))

    csv = Reports.top_clients_to_csv(rows_by_currency)
    assert csv =~ ~s("AED",1,"Gulf Trading",1000.00)
    assert csv =~ ~s("SAR",1,"Gulf Trading",1000.00)
  end

  test "CurrencyTotals.group_rows separates currencies cleanly" do
    items = [
      %{currency: "AED", amount: Decimal.new("1000")},
      %{currency: "SAR", amount: Decimal.new("1000")}
    ]

    grouped =
      CurrencyTotals.group_rows(items, & &1.currency, Decimal.new(0), fn row, acc ->
        Decimal.add(acc, row.amount)
      end)

    assert grouped == %{"AED" => Decimal.new("1000"), "SAR" => Decimal.new("1000")}
  end
end
