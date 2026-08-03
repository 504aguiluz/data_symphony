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
    case fetch_dataset(id) do
      {:ok, dataset} ->
        {:ok, load_preview(socket, dataset)}

      {:error, :not_found} ->
        {:ok, load_empty(socket, "Dataset not found", "We couldn't find a dataset with that id.")}

      {:error, :invalid_id} ->
        {:ok, load_empty(socket, "Invalid dataset id", "That dataset id isn't a valid number.")}
    end
  end

  # Parse the id from the path, keeping "no such dataset" and "malformed id"
  # distinct: a numeric id that has no row is a genuine not-found, while a
  # non-numeric segment is a bad request rather than a missing dataset.
  defp fetch_dataset(id) do
    case Integer.parse(id) do
      {int, ""} -> Datasets.fetch(int)
      _ -> {:error, :invalid_id}
    end
  end

  defp load_empty(socket, title, message) do
    assign(socket,
      page_title: title,
      dataset: nil,
      headers: [],
      rows: [],
      error: nil,
      not_found_message: message
    )
  end

  defp load_preview(socket, dataset) do
    {rows, error} =
      case Datasets.preview(dataset, limit: @preview_limit) do
        {:ok, rows} -> {rows, nil}
        {:error, _reason} -> {[], :unreadable}
      end

    socket
    |> maybe_flash_unreadable(error)
    |> assign(
      page_title: "Preview · #{dataset_name(dataset)}",
      dataset: dataset,
      headers: dataset.column_headers || [],
      rows: rows,
      error: error
    )
  end

  # Bubble the unreadable-blob sad path up as a flash, in addition to the inline
  # message, so a failed streamed read is impossible to miss.
  defp maybe_flash_unreadable(socket, :unreadable) do
    put_flash(
      socket,
      :error,
      "The dataset file could not be read. It may be missing or unreadable."
    )
  end

  defp maybe_flash_unreadable(socket, _error), do: socket

  @impl true
  def render(%{dataset: nil} = assigns) do
    ~H"""
    <main class="ds-shell">
      <.page_header eyebrow="Data Symphony · CSV" title={@page_title} />

      <.panel id="not-found">
        <:title>Not found</:title>
        <p class="ds-empty">{@not_found_message}</p>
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
