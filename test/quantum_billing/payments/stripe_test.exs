defmodule QuantumBilling.Payments.StripeTest do
  use QuantumBilling.DataCase, async: true

  alias QuantumBilling.Payments
  alias QuantumBilling.Payments.StripeClient

  describe "StripeClient.to_minor_units/2" do
    test "converts 2-decimal currencies like AED and USD" do
      assert StripeClient.to_minor_units(Decimal.new("125.50"), "AED") == 12_550
      assert StripeClient.to_minor_units(Decimal.new("10.00"), "USD") == 1_000
    end

    test "applies Stripe 3-decimal rounding rule for KWD, BHD, OMR" do
      assert StripeClient.to_minor_units(Decimal.new("12.345"), "KWD") == 12_350
      assert StripeClient.to_minor_units(Decimal.new("12.344"), "BHD") == 12_340
      assert StripeClient.to_minor_units(Decimal.new("5.000"), "OMR") == 5_000
    end
  end

  describe "StripeClient.verify_signature/4" do
    test "accepts valid signature within tolerance and rejects wrong secret" do
      secret = "whsec_test_business_a"
      other_secret = "whsec_test_business_b"
      payload = ~s({"id":"evt_1","type":"checkout.session.completed"})
      ts = 1_733_500_000
      mac = :crypto.mac(:hmac, :sha256, secret, "#{ts}.#{payload}") |> Base.encode16(case: :lower)
      header = "t=#{ts},v1=#{mac}"

      assert :ok == StripeClient.verify_signature(payload, header, secret, now: ts + 10)

      assert {:error, :invalid_signature} ==
               StripeClient.verify_signature(payload, header, other_secret, now: ts + 10)

      assert {:error, :invalid_signature} ==
               StripeClient.verify_signature(payload, header, secret, now: ts + 500)
    end
  end
end
