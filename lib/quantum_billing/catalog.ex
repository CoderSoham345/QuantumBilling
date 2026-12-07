defmodule QuantumBilling.Catalog do
  @moduledoc """
  Per-business product catalog with search, archiving, CSV import,
  document line snapshot builders, audit logging, and backup/restore helpers.
  """

  import Ecto.Query, warn: false

  alias QuantumBilling.Accounts.Scope
  alias QuantumBilling.Audit
  alias QuantumBilling.Catalog.Product
  alias QuantumBilling.Repo

  @max_csv_bytes 5_242_880

  def list_products(scope, opts \\ []) do
    include_archived? = Keyword.get(opts, :include_archived?, false)
    search = opts |> Keyword.get(:search, "") |> to_string() |> String.trim() |> String.downcase()

    with_business(scope, fn business_id ->
      query =
        from p in Product,
          where: p.business_id == ^business_id,
          order_by: [asc: p.name, asc: p.id]

      query =
        if include_archived? do
          query
        else
          where(query, [p], is_nil(p.archived_at))
        end

      products = Repo.all(query)

      if search == "" do
        products
      else
        Enum.filter(products, fn p ->
          haystack =
            [p.name, p.description, p.hsn_sac, p.vat_category]
            |> Enum.reject(&is_nil/1)
            |> Enum.join(" ")
            |> String.downcase()

          String.contains?(haystack, search)
        end)
      end
    end)
  end

  def get_product!(scope, id) do
    with_business(scope, fn business_id ->
      Repo.get_by!(Product, id: id, business_id: business_id)
    end)
  end

  def change_product(%Product{} = product \\ %Product{}, attrs \\ %{}) do
    Product.changeset(product, attrs)
  end

  def create_product(scope, attrs) do
    with {:ok, business_id} <- business_id(scope) do
      %Product{}
      |> Product.changeset(Map.put(attrs, "business_id", business_id))
      |> Repo.insert()
      |> tap_audit(scope, "product_created")
    end
  end

  def update_product(scope, %Product{} = product, attrs) do
    with :ok <- ensure_same_business(scope, product) do
      product
      |> Product.changeset(Map.delete(attrs, "business_id"))
      |> Repo.update()
      |> tap_audit(scope, "product_updated")
    end
  end

  def archive_product(scope, %Product{} = product) do
    with :ok <- ensure_same_business(scope, product) do
      product
      |> Ecto.Changeset.change(%{archived_at: DateTime.utc_now(:second)})
      |> Repo.update()
      |> tap_audit(scope, "product_archived")
    end
  end

  def unarchive_product(scope, %Product{} = product) do
    with :ok <- ensure_same_business(scope, product) do
      product
      |> Ecto.Changeset.change(%{archived_at: nil})
      |> Repo.update()
      |> tap_audit(scope, "product_unarchived")
    end
  end

  @doc """
  Builds an independent snapshot map for invoice, quotation, or recurring lines
  so later edits to the product never mutate already-issued lines.
  """
  def snapshot_for_line(%Product{} = product) do
    %{
      product_id: product.id,
      description: product.description || product.name,
      hsn_sac: product.hsn_sac,
      unit: product.unit,
      rate_minor: product.rate_minor,
      gst_rate: product.gst_rate,
      vat_category: product.vat_category
    }
  end

  @doc """
  Imports products from CSV content or file path after validating file size
  and required headers.
  """
  def import_csv(scope, csv_content) when is_binary(csv_content) do
    if byte_size(csv_content) > @max_csv_bytes do
      {:error, :file_too_large}
    else
      normalized = String.replace_prefix(csv_content, "\uFEFF", "")

      case parse_csv_rows(normalized) do
        {:ok, []} ->
          {:error, :empty_csv}

        {:ok, [headers | rows]} ->
          header_map =
            headers
            |> Enum.with_index()
            |> Map.new(fn {col, idx} -> {String.trim(String.downcase(col)), idx} end)

          if not Map.has_key?(header_map, "name") do
            {:error, :missing_name_column}
          else
            insert_csv_rows(scope, header_map, rows)
          end

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  def export_backup(scope) do
    list_products(scope, include_archived?: true)
    |> Enum.map(fn p ->
      %{
        "name" => p.name,
        "description" => p.description,
        "kind" => p.kind,
        "hsn_sac" => p.hsn_sac,
        "unit" => p.unit,
        "rate_minor" => p.rate_minor,
        "gst_rate" => p.gst_rate && Decimal.to_string(p.gst_rate),
        "vat_category" => p.vat_category,
        "archived_at" => p.archived_at && DateTime.to_iso8601(p.archived_at)
      }
    end)
  end

  def restore_backup(scope, rows) when is_list(rows) do
    with {:ok, business_id} <- business_id(scope) do
      Enum.reduce_while(rows, {:ok, []}, fn row, {:ok, acc} ->
        archived_at =
          case row["archived_at"] do
            nil ->
              nil

            iso when is_binary(iso) ->
              case DateTime.from_iso8601(iso) do
                {:ok, dt, _} -> dt
                _ -> nil
              end

            _ ->
              nil
          end

        attrs = %{
          "business_id" => business_id,
          "name" => row["name"],
          "description" => row["description"],
          "kind" => row["kind"] || "goods",
          "hsn_sac" => row["hsn_sac"],
          "unit" => row["unit"] || "NOS",
          "rate_minor" => row["rate_minor"] || 0,
          "gst_rate" => row["gst_rate"],
          "vat_category" => row["vat_category"],
          "archived_at" => archived_at
        }

        case %Product{} |> Product.changeset(attrs) |> Repo.insert() do
          {:ok, created} -> {:cont, {:ok, [created | acc]}}
          {:error, cs} -> {:halt, {:error, cs}}
        end
      end)
      |> case do
        {:ok, list} -> {:ok, Enum.reverse(list)}
        error -> error
      end
    end
  end

  defp insert_csv_rows(scope, header_map, rows) do
    results =
      Enum.with_index(rows, 2)
      |> Enum.map(fn {cells, line_no} ->
        attrs = %{
          "name" => cell(cells, header_map, "name"),
          "description" => cell(cells, header_map, "description"),
          "kind" => cell(cells, header_map, "kind") || "goods",
          "hsn_sac" => cell(cells, header_map, "hsn_sac"),
          "unit" => cell(cells, header_map, "unit") || "NOS",
          "rate_minor" => parse_minor(cell(cells, header_map, "rate_minor")),
          "gst_rate" => cell(cells, header_map, "gst_rate"),
          "vat_category" => cell(cells, header_map, "vat_category")
        }

        case create_product(scope, attrs) do
          {:ok, product} -> {:ok, product}
          {:error, cs} -> {:error, %{line: line_no, errors: cs.errors}}
        end
      end)

    created = for {:ok, p} <- results, do: p
    errors = for {:error, err} <- results, do: err

    if created != [] do
      tap_audit_summary(scope, "products_imported", %{count: length(created)})
    end

    {:ok, %{imported: created, errors: errors}}
  end

  defp cell(cells, header_map, key) do
    case Map.get(header_map, key) do
      nil ->
        nil

      idx ->
        val = cells |> Enum.at(idx) |> to_string() |> String.trim()
        if val == "", do: nil, else: val
    end
  end

  defp parse_minor(nil), do: 0

  defp parse_minor(val) when is_binary(val) do
    case Integer.parse(String.trim(val)) do
      {int, ""} -> int
      _ -> 0
    end
  end

  defp parse_csv_rows(content) do
    rows =
      content
      |> String.split(~r/\r?\n/, trim: true)
      |> Enum.map(&split_csv_line/1)

    {:ok, rows}
  end

  defp split_csv_line(line) do
    line
    |> String.split(",")
    |> Enum.map(fn field ->
      field
      |> String.trim()
      |> String.trim_leading("\"")
      |> String.trim_trailing("\"")
      |> String.replace("\"\"", "\"")
    end)
  end

  defp ensure_same_business(scope, %Product{business_id: bid}) do
    case business_id(scope) do
      {:ok, ^bid} -> :ok
      _ -> {:error, :not_found}
    end
  end

  defp business_id(%{business: %{id: id}}), do: {:ok, id}
  defp business_id(_), do: {:error, :no_business}

  defp with_business(scope, fun) do
    case business_id(scope) do
      {:ok, bid} ->
        if function_exported?(Repo, :with_business, 2) do
          Repo.with_business(%{id: bid}, fn -> fun.(bid) end)
        else
          fun.(bid)
        end

      _ ->
        []
    end
  end

  defp tap_audit({:ok, %Product{} = product} = res, scope, action) do
    tap_audit_summary(scope, action, %{product_id: product.id, name: product.name})
    res
  end

  defp tap_audit(other, _scope, _action), do: other

  defp tap_audit_summary(scope, action, details) do
    if Code.ensure_loaded?(Audit) and function_exported?(Audit, :log_event, 3) do
      user_id = scope[:user] && scope[:user][:id]
      Audit.log_event(action, "Product", %{user_id: user_id, details: details})
    end
  end
end
