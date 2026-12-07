defmodule QuantumBilling.StatementsTest do
  use ExUnit.Case, async: true

  alias QuantumBilling.Statements

  test "computes per-currency statement opening, running, and closing balances across date range" do
    client = %{
      id: 1,
      name: "Acme Corp",
      currency: "INR",
      opening_balance: Decimal.new("1000.00"),
      opening_balances: %{"INR" => Decimal.new("1000.00"), "USD" => Decimal.new("200.00")}
    }

    entries = [
      %{
        id: 1,
        type: :invoice,
        date: ~D[2026-10-15],
        reference: "INV-01",
        description: "Prior invoice",
        amount: Decimal.new("500.00"),
        currency: "INR"
      },
      %{
        id: 2,
        type: :invoice,
        date: ~D[2026-11-05],
        reference: "INV-02",
        description: "Nov invoice",
        amount: Decimal.new("800.00"),
        currency: "INR"
      },
      %{
        id: 3,
        type: :payment,
        date: ~D[2026-11-12],
        reference: "PAY-02",
        description: "Partial payment",
        amount: Decimal.new("300.00"),
        currency: "INR"
      },
      %{
        id: 4,
        type: :credit_note,
        date: ~D[2026-11-15],
        reference: "CN-01",
        description: "Credit note",
        amount: Decimal.new("100.00"),
        currency: "INR"
      },
      %{
        id: 5,
        type: :invoice,
        date: ~D[2026-11-08],
        reference: "USD-01",
        description: "USD invoice",
        amount: Decimal.new("50.00"),
        currency: "USD"
      }
    ]

    stmt = Statements.client_statement(client, ~D[2026-11-01], ~D[2026-11-30], entries: entries)

    inr = stmt.currencies["INR"]
    assert Decimal.equal?(inr.opening_balance, Decimal.new("1500.00"))

    assert Enum.map(inr.entries, & &1.running_balance) == [
             Decimal.new("2300.00"),
             Decimal.new("2000.00"),
             Decimal.new("1900.00")
           ]

    assert Decimal.equal?(inr.closing_balance, Decimal.new("1900.00"))

    usd = stmt.currencies["USD"]
    assert Decimal.equal?(usd.opening_balance, Decimal.new("200.00"))
    assert Decimal.equal?(usd.closing_balance, Decimal.new("250.00"))
  end

  test "buckets overdue invoices into Current, 1-30, 31-60, 61-90, and 90+ per currency" do
    as_of = ~D[2026-12-07]

    invoices = [
      %{
        client_id: 1,
        client_name: "Alpha",
        currency: "INR",
        due_date: ~D[2026-12-10],
        total: Decimal.new("100"),
        status: "unpaid"
      },
      %{
        client_id: 1,
        client_name: "Alpha",
        currency: "INR",
        due_date: ~D[2026-11-20],
        total: Decimal.new("200"),
        status: "unpaid"
      },
      %{
        client_id: 1,
        client_name: "Alpha",
        currency: "INR",
        due_date: ~D[2026-10-25],
        total: Decimal.new("300"),
        status: "unpaid"
      },
      %{
        client_id: 1,
        client_name: "Alpha",
        currency: "INR",
        due_date: ~D[2026-09-20],
        total: Decimal.new("400"),
        status: "unpaid"
      },
      %{
        client_id: 1,
        client_name: "Alpha",
        currency: "INR",
        due_date: ~D[2026-07-01],
        total: Decimal.new("500"),
        status: "unpaid"
      }
    ]

    report = Statements.ageing_report(as_of, invoices: invoices)
    [alpha] = report.currencies["INR"].clients

    assert Decimal.equal?(alpha.buckets.current, Decimal.new("100"))
    assert Decimal.equal?(alpha.buckets[:"1_30"], Decimal.new("200"))
    assert Decimal.equal?(alpha.buckets[:"31_60"], Decimal.new("300"))
    assert Decimal.equal?(alpha.buckets[:"61_90"], Decimal.new("400"))
    assert Decimal.equal?(alpha.buckets[:"90_plus"], Decimal.new("500"))
    assert Decimal.equal?(alpha.total, Decimal.new("1500"))
  end
end
