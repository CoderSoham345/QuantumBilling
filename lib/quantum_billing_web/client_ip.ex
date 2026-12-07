defmodule QuantumBillingWeb.ClientIP do
  @moduledoc """
  Resolves the client IP address from a connection or peer + headers, respecting
  configured trusted proxies and normalizing IPv4-mapped IPv6 addresses.
  """

  import Bitwise

  @ipv4_mapped_prefix {0, 0, 0, 0, 0, 0xFFFF}

  @doc """
  Resolves the client IP string from a `%Plug.Conn{}` or `{peer_ip, headers}` tuple.

  Options:
    * `:trusted_proxies` — list of CIDR strings or IP strings/tuples (defaults to
      configured `:trusted_proxies` or `TRUSTED_PROXIES` env var).
  """
  def resolve(%Plug.Conn{} = conn, opts \\ []) do
    headers = conn.req_headers || []
    resolve({conn.remote_ip, headers}, opts)
  end

  def resolve({peer_ip, headers}, opts) when is_list(headers) do
    trusted_cidrs =
      parse_trusted_proxies(Keyword.get(opts, :trusted_proxies) || configured_proxies())

    normalized_peer = normalize_ip(peer_ip)

    if normalized_peer && trusted_ip?(normalized_peer, trusted_cidrs) do
      case extract_client_from_xff(headers, trusted_cidrs) do
        {:ok, client_ip} -> format_ip(client_ip)
        :none -> format_ip(normalized_peer)
      end
    else
      format_ip(normalized_peer)
    end
  end

  def resolve(_other, _opts), do: nil

  @doc """
  Normalizes an IP tuple or IP string, converting IPv4-mapped IPv6 addresses
  (`::ffff:a.b.c.d` / `{0, 0, 0, 0, 0, 16#FFFF, ...}`) into IPv4 `{a, b, c, d}`.
  Returns `nil` when input is invalid or unparseable.
  """
  def normalize_ip(nil), do: nil

  def normalize_ip({a, b, c, d} = ip)
      when is_integer(a) and is_integer(b) and is_integer(c) and is_integer(d) and
             a in 0..255 and b in 0..255 and c in 0..255 and d in 0..255 do
    ip
  end

  def normalize_ip({0, 0, 0, 0, 0, 0xFFFF, hi, lo})
      when is_integer(hi) and is_integer(lo) and hi in 0..0xFFFF and lo in 0..0xFFFF do
    {
      hi >>> 8 &&& 0xFF,
      hi &&& 0xFF,
      lo >>> 8 &&& 0xFF,
      lo &&& 0xFF
    }
  end

  def normalize_ip({g1, g2, g3, g4, g5, g6, g7, g8} = ip)
      when is_integer(g1) and is_integer(g2) and is_integer(g3) and is_integer(g4) and
             is_integer(g5) and is_integer(g6) and is_integer(g7) and is_integer(g8) and
             g1 in 0..0xFFFF and g2 in 0..0xFFFF and g3 in 0..0xFFFF and g4 in 0..0xFFFF and
             g5 in 0..0xFFFF and g6 in 0..0xFFFF and g7 in 0..0xFFFF and g8 in 0..0xFFFF do
    ip
  end

  def normalize_ip(ip_str) when is_binary(ip_str) do
    cleaned =
      ip_str
      |> String.trim()
      |> strip_brackets_and_zone()

    cond do
      cleaned == "" ->
        nil

      String.starts_with?(String.downcase(cleaned), "::ffff:") ->
        ipv4_part = String.slice(cleaned, 7..-1//1)
        parse_ipv4_string(ipv4_part)

      true ->
        parse_any_ip_string(cleaned)
    end
  end

  def normalize_ip(_), do: nil

  @doc """
  Formats a normalized or raw IP tuple/string into standard string form without
  preserving `::ffff:` on IPv4-mapped addresses.
  """
  def format_ip(nil), do: nil

  def format_ip(ip) do
    case normalize_ip(ip) do
      nil -> nil
      normalized -> :inet.ntoa(normalized) |> to_string()
    end
  end

  defp extract_client_from_xff(headers, trusted_cidrs) do
    xff_values =
      for {key, val} <- headers,
          String.downcase(to_string(key)) == "x-forwarded-for",
          part <- String.split(to_string(val), ","),
          trimmed = String.trim(part),
          trimmed != "" do
        trimmed
      end

    # Walk right-to-left to find the first non-trusted hop added before trusted proxies.
    xff_values
    |> Enum.reverse()
    |> Enum.find_value(:none, fn raw_hop ->
      case normalize_ip(raw_hop) do
        nil -> nil
        hop_ip -> if trusted_ip?(hop_ip, trusted_cidrs), do: nil, else: {:ok, hop_ip}
      end
    end)
  end

  defp trusted_ip?(_ip, []), do: false

  defp trusted_ip?(ip, cidrs) do
    case normalize_ip(ip) do
      nil -> false
      norm_ip -> Enum.any?(cidrs, &ip_in_cidr?(norm_ip, &1))
    end
  end

  defp ip_in_cidr?(ip, {net_ip, prefix_len}) when tuple_size(ip) == tuple_size(net_ip) do
    total_bits = tuple_size(ip) * 8

    if prefix_len < 0 or prefix_len > total_bits do
      false
    else
      ip_int = ip_to_integer(ip)
      net_int = ip_to_integer(net_ip)
      shift = total_bits - prefix_len
      ip_int >>> shift == net_int >>> shift
    end
  end

  defp ip_in_cidr?(_ip, _cidr), do: false

  defp ip_to_integer({a, b, c, d}) do
    a <<< 24 ||| b <<< 16 ||| c <<< 8 ||| d
  end

  defp ip_to_integer({g1, g2, g3, g4, g5, g6, g7, g8}) do
    Enum.reduce([g1, g2, g3, g4, g5, g6, g7, g8], 0, fn part, acc ->
      acc <<< 16 ||| part
    end)
  end

  defp parse_trusted_proxies(nil), do: []

  defp parse_trusted_proxies(proxies) when is_binary(proxies) do
    proxies
    |> String.split([",", ";", " "], trim: true)
    |> Enum.flat_map(&parse_single_cidr/1)
  end

  defp parse_trusted_proxies(proxies) when is_list(proxies) do
    Enum.flat_map(proxies, fn
      entry when is_binary(entry) -> parse_single_cidr(entry)
      entry -> parse_single_cidr(to_string(entry))
    end)
  end

  defp parse_trusted_proxies(_), do: []

  defp parse_single_cidr(entry) do
    trimmed = String.trim(entry)

    case String.split(trimmed, "/") do
      [ip_part] ->
        case normalize_ip(ip_part) do
          nil -> []
          {_, _, _, _} = ip -> [{ip, 32}]
          {_, _, _, _, _, _, _, _} = ip -> [{ip, 128}]
        end

      [ip_part, mask_str] ->
        with {prefix_len, ""} <- Integer.parse(String.trim(mask_str)),
             {_, _, _, _} = ip when prefix_len in 0..32 <- normalize_ip(ip_part) do
          [{ip, prefix_len}]
        else
          _ ->
            case {Integer.parse(String.trim(mask_str)), normalize_ip(ip_part)} do
              {{prefix_len, ""}, {_, _, _, _, _, _, _, _} = ip} when prefix_len in 0..128 ->
                [{ip, prefix_len}]

              _ ->
                []
            end
        end

      _ ->
        []
    end
  end

  defp parse_ipv4_string(str) do
    case :inet.parse_ipv4_address(String.to_charlist(str)) do
      {:ok, ip} -> normalize_ip(ip)
      {:error, _} -> nil
    end
  end

  defp parse_any_ip_string(str) do
    charlist = String.to_charlist(str)

    case :inet.parse_address(charlist) do
      {:ok, ip} -> normalize_ip(ip)
      {:error, _} -> nil
    end
  end

  defp strip_brackets_and_zone(str) do
    without_zone =
      case String.split(str, "%", parts: 2) do
        [base, _zone] -> base
        [base] -> base
      end

    cond do
      String.starts_with?(without_zone, "[") and String.ends_with?(without_zone, "]") ->
        String.slice(without_zone, 1..(String.length(without_zone) - 2))

      true ->
        without_zone
    end
  end

  defp configured_proxies do
    Application.get_env(:quantum_billing, :trusted_proxies) ||
      System.get_env("TRUSTED_PROXIES")
  end
end
