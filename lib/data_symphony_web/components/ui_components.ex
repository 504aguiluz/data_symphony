defmodule DataSymphonyWeb.UIComponents do
  @moduledoc """
  Reusable presentational building blocks for Data Symphony pages.

  These primitives back the CSV upload experience and are intentionally
  source-agnostic, so future ingestion pages (weather, traffic, finances)
  can reuse the same masthead, panels, drop zone, and stat readouts rather
  than re-styling each screen.
  """
  use Phoenix.Component

  import DataSymphonyWeb.CoreComponents

  alias Phoenix.LiveView.JS

  # Cap on how many individual parse errors are listed per file; the remainder
  # is summarized as a count so a badly formatted upload cannot flood the UI.
  @max_displayed_errors 10

  @doc "Page masthead with an eyebrow, a title, and optional actions."
  attr :eyebrow, :string, default: nil
  attr :title, :string, required: true
  slot :actions

  def page_header(assigns) do
    ~H"""
    <header class="ds-masthead">
      <div>
        <p :if={@eyebrow} class="ds-eyebrow">{@eyebrow}</p>
        <h1 class="ds-title">{@title}</h1>
      </div>
      <div :if={@actions != []} class="ds-masthead-actions">{render_slot(@actions)}</div>
    </header>
    """
  end

  @doc "A bordered content panel with a heading and an optional meta badge."
  attr :id, :string, required: true
  attr :class, :string, default: nil
  slot :title, required: true
  slot :meta
  slot :inner_block, required: true

  def panel(assigns) do
    ~H"""
    <section id={@id} class={["ds-panel", @class]} aria-labelledby={"#{@id}-title"}>
      <div class="ds-panel-heading">
        <h2 id={"#{@id}-title"}>{render_slot(@title)}</h2>
        <span :if={@meta != []} class="ds-meta">{render_slot(@meta)}</span>
      </div>
      {render_slot(@inner_block)}
    </section>
    """
  end

  @doc """
  Drag-and-drop plus file-picker drop zone bound to a LiveView upload.

  Pass the `Phoenix.LiveView.UploadConfig` from `@uploads`. Dropping a file
  onto the zone and clicking it to open the picker feed the same upload entry.
  """
  attr :id, :string, required: true
  attr :upload, Phoenix.LiveView.UploadConfig, required: true
  attr :prompt, :string, default: "Drag a file here, or click to browse"
  attr :hint, :string, default: nil

  def dropzone(assigns) do
    ~H"""
    <label id={@id} class="ds-dropzone" phx-drop-target={@upload.ref}>
      <.live_file_input upload={@upload} />
      <span class="ds-dropzone-prompt">{@prompt}</span>
      <span :if={@hint} class="ds-dropzone-hint">{@hint}</span>
    </label>
    """
  end

  @doc "A responsive grid of labelled stats; used for limits and metadata."
  slot :inner_block, required: true

  def stat_list(assigns) do
    ~H"""
    <ul class="ds-stat-list">{render_slot(@inner_block)}</ul>
    """
  end

  @doc "A single labelled value rendered inside a `stat_list/1`."
  attr :label, :string, required: true
  attr :value, :string, required: true

  def stat(assigns) do
    ~H"""
    <li class="ds-stat">
      <span class="ds-stat-label">{@label}</span>
      <span class="ds-stat-value">{@value}</span>
    </li>
    """
  end

  @doc "Not-found panel for the dataset preview, given a user-facing message."
  attr :message, :string, required: true

  def dataset_not_found(assigns) do
    ~H"""
    <.panel id="not-found">
      <:title>Not found</:title>
      <p class="ds-empty">{@message}</p>
    </.panel>
    """
  end

  @doc "Overview panel: a dataset's source, counts, and column headers."
  attr :dataset, :map, required: true
  attr :headers, :list, required: true

  def dataset_overview(assigns) do
    ~H"""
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
    """
  end

  @doc """
  Row-preview panel: the streamed sample rows, or the empty/unreadable states.

  `error` is `:unreadable` when the blob could not be read, otherwise `nil`.
  """
  attr :headers, :list, required: true
  attr :rows, :list, required: true
  attr :error, :atom, default: nil

  def dataset_row_preview(assigns) do
    ~H"""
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
    """
  end

  @doc "The dataset's display name, falling back when the source is unknown."
  def dataset_name(%{source: %{original_filename: name}}) when is_binary(name), do: name
  def dataset_name(_dataset), do: "Dataset preview"

  @doc """
  Renders the parser outcome for a single staged file: a clean success state
  with the measured shape, or the aggregated errors with row/column context.

  The error list is capped at `@max_displayed_errors`; the remainder is shown
  as a count so a badly formatted file cannot flood the page.
  """
  attr :id, :string, required: true
  attr :parse, :any, required: true

  def parse_report(%{parse: {:ok, attrs}} = assigns) do
    assigns = assign(assigns, :attrs, attrs)

    ~H"""
    <div class="ds-parse ds-parse--ok" id={"parse-#{@id}"}>
      <p class="ds-parse-status">No errors — ready to import.</p>
      <p class="ds-file-meta">
        {format_count(@attrs.row_count)} rows · {@attrs.column_count} columns · {format_bytes(
          @attrs.byte_size
        )}
      </p>
    </div>
    """
  end

  def parse_report(%{parse: {:error, errors}} = assigns) do
    total = length(errors)
    shown = Enum.take(errors, @max_displayed_errors)
    hidden = total - length(shown)
    assigns = assign(assigns, shown: shown, total: total, hidden: hidden)

    ~H"""
    <div class="ds-parse ds-parse--error" id={"parse-#{@id}"}>
      <p class="ds-parse-status">
        {@total} {ngettext_error(@total)} found — fix and re-upload.
      </p>
      <ul class="ds-parse-errors">
        <li :for={error <- @shown} class="ds-error">
          <span :if={location(error) != nil} class="ds-parse-loc">{location(error)}</span>
          {error.message}
        </li>
      </ul>
      <p :if={@hidden > 0} class="ds-file-meta">
        + {format_count(@hidden)} more not shown.
      </p>
    </div>
    """
  end

  @doc """
  Opt-in truncation confirmation. Shown only when an over-limit file's
  problems are all limit overflows; it summarizes exactly what will be dropped
  — using the configured caps as the single source of truth — before the user
  confirms. Cancelling (button, escape, or click-away) leaves the reject flow.
  """
  attr :pending, :map, required: true
  attr :limits, :map, required: true

  def truncate_modal(assigns) do
    ~H"""
    <.modal id="truncate-modal" show on_cancel={JS.push("cancel_truncate")}>
      <div class="ds-truncate" id="truncate-summary">
        <h2 class="ds-truncate-title">Over the limits — auto-truncate {@pending.name}?</h2>
        <p class="ds-truncate-lead">
          This file exceeds the configured limits. Import it anyway by trimming it to
          the caps below, or cancel to fix and re-upload it yourself.
        </p>
        <ul class="ds-truncate-list">
          <li :if={@pending.summary.dropped_rows > 0}>
            Drop {format_count(@pending.summary.dropped_rows)} row(s) beyond the {format_count(
              @limits.max_row_count
            )}-row cap.
          </li>
          <li :if={@pending.summary.dropped_columns > 0}>
            Drop {format_count(@pending.summary.dropped_columns)} column(s) beyond the {format_count(
              @limits.max_column_count
            )}-column cap.
          </li>
          <li :if={@pending.summary.truncated_cells > 0}>
            Shorten {format_count(@pending.summary.truncated_cells)} cell(s) longer than {format_bytes(
              @limits.max_cell_length
            )}.
          </li>
          <li>
            Final size {format_bytes(@pending.summary.new_byte_size)} (was {format_bytes(
              @pending.summary.original_byte_size
            )}).
          </li>
        </ul>
        <div class="ds-truncate-actions">
          <button
            type="button"
            id="confirm-truncate"
            class="ds-button ds-button--primary"
            phx-click="confirm_truncate"
          >
            Truncate and import
          </button>
          <button type="button" id="cancel-truncate" class="ds-button" phx-click="cancel_truncate">
            Cancel
          </button>
        </div>
      </div>
    </.modal>
    """
  end

  # Human-readable row/column prefix for a parse error, or nil when the error
  # is file-level (e.g. an empty file or a byte-size overflow).
  defp location(%{row: nil, column: _}), do: nil
  defp location(%{row: row, column: nil}), do: "Row #{row}:"
  defp location(%{row: row, column: column}), do: "Row #{row}, Col #{column}:"

  defp ngettext_error(1), do: "error"
  defp ngettext_error(_), do: "errors"

  defp format_bytes(bytes) when bytes >= 1_048_576, do: "#{Float.round(bytes / 1_048_576, 1)} MB"
  defp format_bytes(bytes) when bytes >= 1_024, do: "#{Float.round(bytes / 1_024, 1)} KB"
  defp format_bytes(bytes), do: "#{bytes} B"

  defp format_count(count) do
    String.replace(Integer.to_string(count), ~r/\B(?=(\d{3})+(?!\d))/, ",")
  end
end
