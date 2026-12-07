defmodule QuantumBillingWeb.ClientIPTest do
  use ExUnit.Case, async: true

  alias QuantumBillingWeb.ClientIP

  describe "normalize_ip/1 and format_ip/1" do
    test "normalizes IPv4-mapped IPv6 tuple from Docker network (::ffff:172.19.0.4)" do
      # ::ffff:172.19.0.4 -> 0xAC13.0x0004
      mapped_tuple = {0, 0, 0, 0, 0, 0xFFFF, 0xAC13, 0x0004}

      assert ClientIP.normalize_ip(mapped_tuple) == {172, 19, 0, 4}
      assert ClientIP.format_ip(mapped_tuple) == "172.19.0.4"
      assert ClientIP.format_ip("::ffff:172.19.0.4") == "172.19.0.4"
    end

    test "returns nil on invalid or empty input without raising" do
      assert ClientIP.normalize_ip(nil) == nil
      assert ClientIP.normalize_ip("") == nil
      assert ClientIP.normalize_ip("not-an-ip") == nil
      assert ClientIP.format_ip("not-an-ip") == nil
    end
  end

  describe "resolve/2" do
    test "resolves client IP through trusted Docker/Coolify proxy CIDR" do
      peer = {0, 0, 0, 0, 0, 0xFFFF, 0xAC13, 0x0004}
      headers = [{"x-forwarded-for", "203.0.113.7, 172.19.0.4"}]

      assert ClientIP.resolve({peer, headers}, trusted_proxies: ["172.16.0.0/12"]) ==
               "203.0.113.7"
    end

    test "falls back to normalized peer IP when peer is untrusted" do
      peer = {0, 0, 0, 0, 0, 0xFFFF, 0xAC13, 0x0004}
      headers = [{"x-forwarded-for", "203.0.113.7"}]

      assert ClientIP.resolve({peer, headers}, trusted_proxies: []) == "172.19.0.4"
    end

    test "falls back to normalized peer IP when all forwarded hops are trusted" do
      peer = {172, 19, 0, 4}
      headers = [{"x-forwarded-for", "172.18.0.2, 172.19.0.4"}]

      assert ClientIP.resolve({peer, headers}, trusted_proxies: ["172.16.0.0/12"]) ==
               "172.19.0.4"
    end

    test "works with %Plug.Conn{} remote_ip and headers" do
      conn = %Plug.Conn{
        remote_ip: {0, 0, 0, 0, 0, 0xFFFF, 0xAC13, 0x0004},
        req_headers: [{"x-forwarded-for", "203.0.113.7"}]
      }

      assert ClientIP.resolve(conn, trusted_proxies: ["172.16.0.0/12"]) == "203.0.113.7"
    end
  end
end
