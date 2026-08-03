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
      <.dataset_not_found message={@not_found_message} />
    </main>
    """
  end

  def render(assigns) do
    ~H"""
    <main class="ds-shell">
      <.page_header eyebrow="Data Symphony · CSV" title={dataset_name(@dataset)} />
      <.dataset_overview dataset={@dataset} headers={@headers} />
      <.dataset_row_preview headers={@headers} rows={@rows} error={@error} />
    </main>
    """
  end
end
