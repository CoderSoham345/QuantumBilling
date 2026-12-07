defmodule QuantumBilling.CurrencyTotals do
  @moduledoc """
  Groups monetary and tax sums by invoice currency without cross-currency addition.
  """

  def normalize(nil, fallback \\ "INR"), do: normalize(fallback, "INR")

  def normalize(currency, fallback) when is_binary(currency) do
    case String.trim(currency) do
      "" -> fallback |> to_string() |> String.trim() |> String.upcase()
      code -> String.upcase(code)
    end
  end

  def normalize(other, fallback), do: normalize(to_string(other), fallback)

  def add_decimal(map, key, %Decimal{} = amount) do
    Map.update(map, key, amount, &Decimal.add(&1, amount))
  end

  def add_decimal(map, key, nil), do: Map.update(map, key, Decimal.new(0), & &1)

  def add_decimal(map, key, val) do
    dec = Decimal.new(to_string(val))
    Map.update(map, key, dec, &Decimal.add(&1, dec))
  end

  def group_rows(rows, currency_fn, zero_acc, reducer_fn) when is_list(rows) do
    rows
    |> Enum.group_by(currency_fn)
    |> Map.new(fn {currency, group} ->
      {currency, Enum.reduce(group, zero_acc, fn row, acc -> reducer_fn.(row, acc) end)}
    end)
  end
end
