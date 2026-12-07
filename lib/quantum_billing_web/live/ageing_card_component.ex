defmodule QuantumBillingWeb.AgeingCardComponent do
  @moduledoc """
  Dashboard card rendering receivables ageing buckets (Current, 1-30, 31-60,
  61-90, 90+ days) per currency with CSV download support.
  """
  use QuantumBillingWeb, :live_component

  alias QuantumBilling.Statements

  @impl true
  def update(assigns, socket) do
    as_of = assigns[:as_of] || Date.utc_today()
    report = assigns[:report] || Statements.ageing_report(as_of)

    {:ok,
     socket
     |> assign(assigns)
     |> assign(:as_of, as_of)
     |> assign(:report, report)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section
      id="receivables-ageing-card"
      class="rounded-box border border-base-300 bg-base-100 p-4 shadow-sm"
    >
      <div class="mb-3 flex items-center justify-between gap-2">
        <div>
          <h2 class="text-base font-semibold">Receivables Ageing</h2>
          
          <p class="text-xs text-base-content/60">As of {Date.to_iso8601(@as_of)}</p>
        </div>
        
        <a
          href={~p"/reports/ageing.csv?as_of=#{Date.to_iso8601(@as_of)}"}
          class="btn btn-xs btn-outline"
        >
          Export CSV
        </a>
      </div>
      
      <div :if={map_size(@report.currencies) == 0} class="py-4 text-sm text-base-content/60">
        No outstanding overdue or current invoices.
      </div>
      
      <div :for={{currency, table} <- Enum.sort(@report.currencies)} class="mt-4 first:mt-0">
        <div class="mb-1.5 text-xs font-semibold uppercase tracking-wide text-base-content/70">
          {currency}
        </div>
        
        <div class="overflow-x-auto">
          <table class="table table-xs w-full">
            <thead>
              <tr>
                <th>Client</th>
                
                <th class="text-right">Current</th>
                
                <th class="text-right">1–30</th>
                
                <th class="text-right">31–60</th>
                
                <th class="text-right">61–90</th>
                
                <th class="text-right">90+</th>
                
                <th class="text-right">Total</th>
              </tr>
            </thead>
            
            <tbody>
              <tr :for={row <- table.clients}>
                <td>{row.client_name}</td>
                
                <td class="text-right">{Decimal.to_string(row.buckets.current)}</td>
                
                <td class="text-right">{Decimal.to_string(row.buckets[:"1_30"])}</td>
                
                <td class="text-right">{Decimal.to_string(row.buckets[:"31_60"])}</td>
                
                <td class="text-right">{Decimal.to_string(row.buckets[:"61_90"])}</td>
                
                <td class="text-right">{Decimal.to_string(row.buckets[:"90_plus"])}</td>
                
                <td class="text-right font-semibold">{Decimal.to_string(row.total)}</td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </section>
    """
  end
end
