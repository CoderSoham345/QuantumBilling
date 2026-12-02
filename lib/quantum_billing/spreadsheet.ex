defp unzip_one(binary, entry_name, max_bytes \\ @max_unzipped)
       when is_binary(binary) and is_integer(max_bytes) and max_bytes >= 0 do
    with {:ok, method, compressed} <- extract_local_entry(binary, entry_name) do
      inflate_bounded(method, compressed, max_bytes)
    end
  end

  defp extract_local_entry(binary, target_name) do
    find_local_header(binary, target_name)
  end

  defp find_local_header(
         <<0x04034B50::little-32, _ver::little-16, flags::little-16, method::little-16,
           _time::little-16, _date::little-16, _crc::little-32, comp_size::little-32,
           _uncomp_size::little-32, name_len::little-16, extra_len::little-16,
           rest::binary>>,
         target_name
       ) do
    header_data_len = name_len + extra_len

    case rest do
      <<name::binary-size(name_len), _extra::binary-size(extra_len), payload_and_tail::binary>> ->
        if Bitwise.band(flags, 0x0008) != 0 and comp_size == 0 do
          {:error, :too_large}
        else
          case payload_and_tail do
            <<compressed::binary-size(comp_size), tail::binary>> ->
              if name == target_name do
                {:ok, method, compressed}
              else
                find_local_header(tail, target_name)
              end

            _ ->
              {:error, :corrupt_zip}
          end
        end

      _ when byte_size(rest) < header_data_len ->
        {:error, :corrupt_zip}
    end
  end

  defp find_local_header(_, _target_name), do: {:error, :enoent}

  defp inflate_bounded(0, data, max_bytes) do
    if byte_size(data) > max_bytes, do: {:error, :too_large}, else: {:ok, data}
  end

  defp inflate_bounded(8, compressed, max_bytes) do
    z = :zlib.open()

    try do
      :ok = :zlib.inflateInit(z, -15)
      do_safe_inflate(z, compressed, max_bytes, 0, [])
    after
      try do
        :zlib.inflateEnd(z)
      catch
        _, _ -> :ok
      end

      :zlib.close(z)
    end
  end

  defp inflate_bounded(_, _, _), do: {:error, :unsupported_compression}

  defp do_safe_inflate(z, input, max_bytes, total, acc) do
    case :zlib.safeInflate(z, input) do
      {:continue, chunk} ->
        chunk_bytes = IO.iodata_length(chunk)
        new_total = total + chunk_bytes

        if new_total > max_bytes do
          {:error, :too_large}
        else
          do_safe_inflate(z, [], max_bytes, new_total, [chunk | acc])
        end

      {:finished, chunk} ->
        chunk_bytes = IO.iodata_length(chunk)
        new_total = total + chunk_bytes

        if new_total > max_bytes do
          {:error, :too_large}
        else
          {:ok, IO.iodata_to_binary(Enum.reverse([chunk | acc]))}
        end
    end
  end