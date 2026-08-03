defmodule DataSymphonyWeb.DatasetPreviewLiveTest do
  @moduledoc """
  Guards DS-4: dataset preview LiveView acceptance criteria.

  1. Preview shows headers and counts.
  2. First N rows streamed from blob storage.
  3. Graceful handling when the blob is missing/unreadable.
  """
  use DataSymphonyWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias DataSymphony.BlobStorage
  alias DataSymphony.Datasets

  @contents "name,score\nada,42\ngrace,99\n"

  # Persists a dataset row and, unless `blob?: false`, writes its CSV to blob
  # storage so the preview has something to stream.
  defp create_dataset(opts \\ []) do
    ref = "datasets/preview-#{System.unique_integer([:positive])}/original.csv"
    if Keyword.get(opts, :blob?, true), do: {:ok, ^ref} = BlobStorage.put(ref, @contents)

    {:ok, dataset} =
      Datasets.create(%{
        column_headers: ["name", "score"],
        row_count: 2,
        column_count: 2,
        byte_size: byte_size(@contents),
        original_blob_ref: ref,
        source: %{
          "__type__" => "csv",
          "original_filename" => "scores.csv",
          "uploaded_at" => ~U[2026-06-30 12:00:00Z]
        }
      })

    dataset
  end

  describe "criterion 1: preview shows headers and counts" do
    test "renders the stored headers and measured counts", %{conn: conn} do
      dataset = create_dataset()

      {:ok, view, _html} = live(conn, ~p"/datasets/#{dataset.id}")

      assert has_element?(view, "#overview")
      assert has_element?(view, "#headers", "name")
      assert has_element?(view, "#headers", "score")

      overview = view |> element("#overview") |> render()
      assert overview =~ "Rows"
      assert overview =~ "Columns"
      assert overview =~ "File size"
      assert overview =~ "2"
    end
  end

  describe "criterion 2: first N rows streamed from blob storage" do
    test "renders the data rows read from the blob", %{conn: conn} do
      dataset = create_dataset()

      {:ok, view, _html} = live(conn, ~p"/datasets/#{dataset.id}")

      assert has_element?(view, "#preview-table")
      assert has_element?(view, "#preview-row-0")
      assert has_element?(view, "#preview-row-1")

      table = view |> element("#preview-table") |> render()
      assert table =~ "ada"
      assert table =~ "42"
      assert table =~ "grace"
      assert table =~ "99"
    end
  end

  describe "criterion 3: graceful handling when the blob is missing/unreadable" do
    test "shows an inline error and flashes when the blob cannot be read", %{conn: conn} do
      dataset = create_dataset(blob?: false)

      {:ok, view, html} = live(conn, ~p"/datasets/#{dataset.id}")

      assert has_element?(view, "#preview-error")
      refute has_element?(view, "#preview-table")
      assert html =~ "The dataset file could not be read."
    end

    test "renders a not-found state for an unknown id", %{conn: conn} do
      dataset = create_dataset()

      {:ok, view, _html} = live(conn, ~p"/datasets/#{dataset.id + 1}")

      assert has_element?(view, "#not-found", "We couldn't find a dataset with that id.")
      refute has_element?(view, "#overview")
    end

    test "renders an invalid-id state for a non-integer id", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/datasets/not-an-id")

      assert has_element?(view, "#not-found", "That dataset id isn't a valid number.")
    end
  end
end
