defmodule DataSymphonyWeb.DatasetPreviewLive do
  @moduledoc """
  DS-4: the dataset preview experience.

  Shows a dataset's headers and measured counts alongside the first N data rows
  streamed from blob storage via `DataSymphony.Datasets.preview/2` — headers and
  counts come from the stored row, so only the sample rows touch the blob.

  A missing or unreadable blob degrades to an inline message rather than
  crashing, and an unknown id renders a not-found state.
  """
  use DataSymphonyWeb, :live_view

  alias DataSymphony.Datasets

  # Number of data rows shown in the preview table.
  @preview_limit 20

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    {:ok, load(socket, id)}
  end

  defp load(socket, id) do
    case fetch_dataset(id) do
      {:ok, dataset} ->
        load_preview(socket, dataset)

      {:error, :not_found} ->
        assign(socket,
          page_title: "Dataset not found",
          dataset: nil,
          headers: [],
          rows: [],
          error: :not_found
        )
    end
  end

  # Guard the numeric id before it reaches the query: a non-integer path segment
  # is a not-found preview, not a cast crash.
  defp fetch_dataset(id) do
    case Integer.parse(id) do
      {int, ""} -> Datasets.fetch(int)
      _ -> {:error, :not_found}
    end
  end

  defp load_preview(socket, dataset) do
    {rows, error} =
      case Datasets.preview(dataset, limit: @preview_limit) do
        {:ok, rows} -> {rows, nil}
        {:error, _reason} -> {[], :unreadable}
      end

    assign(socket,
      page_title: "Preview · #{dataset_name(dataset)}",
      dataset: dataset,
      headers: dataset.column_headers || [],
      rows: rows,
      error: error
    )
  end

  @impl true
  def render(%{dataset: nil} = assigns) do
    ~H"""
    <main class="ds-shell">
      <.page_header eyebrow="Data Symphony · CSV" title="Dataset not found." />

      <.panel id="not-found">
        <:title>Not found</:title>
        <p class="ds-empty">We couldn't find a dataset with that id.</p>
      </.panel>
    </main>
    """
  end

  def render(assigns) do
    ~H"""
    <main class="ds-shell">
      <.page_header eyebrow="Data Symphony · CSV" title={dataset_name(@dataset)} />

      <.panel id="overview">
        <:title>Overview</:title>
        <:meta>{@dataset.source_type}</:meta>
        <.stat_list>
          <.stat label="Rows" value={format_count(@dataset.row_count)} />
          <.stat label="Columns" value={format_count(@dataset.column_count)} />
          <.stat label="File size" value={format_bytes(@dataset.byte_size)} />
        </.stat_list>
        <ul id="headers" class="ds-header-list">
          <li :for={header <- @headers} class="ds-stat-label">{header}</li>
        </ul>
      </.panel>

      <.panel id="preview">
        <:title>Row preview</:title>
        <:meta>first {format_count(length(@rows))} row(s)</:meta>

        <p :if={@error == :unreadable} id="preview-error" class="ds-error">
          The dataset file could not be read. It may be missing or unreadable.
        </p>

        <p :if={@error == nil and @rows == []} id="preview-empty" class="ds-empty">
          This dataset has no rows to preview.
        </p>

        <table :if={@rows != []} id="preview-table" class="ds-table">
          <thead>
            <tr>
              <th :for={header <- @headers}>{header}</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={{row, index} <- Enum.with_index(@rows)} id={"preview-row-#{index}"}>
              <td :for={cell <- row}>{cell}</td>
            </tr>
          </tbody>
        </table>
      </.panel>
    </main>
    """
  end

  defp dataset_name(%{source: %{original_filename: name}}) when is_binary(name), do: name
  defp dataset_name(_dataset), do: "Dataset preview"

  defp format_bytes(bytes) when bytes >= 1_048_576, do: "#{Float.round(bytes / 1_048_576, 1)} MB"
  defp format_bytes(bytes) when bytes >= 1_024, do: "#{Float.round(bytes / 1_024, 1)} KB"
  defp format_bytes(bytes), do: "#{bytes} B"

  defp format_count(count) do
    String.replace(Integer.to_string(count), ~r/\B(?=(\d{3})+(?!\d))/, ",")
  end
end
