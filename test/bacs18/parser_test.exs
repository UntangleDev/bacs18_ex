defmodule Bacs18.ParserTest do
  use ExUnit.Case, async: true

  alias Bacs18.{Error, Generator, Parser, Record, Submission}
  alias Bacs18.File, as: BacsFile
  alias Bacs18.Labels.{HDR1, HDR2, UHL1, VOL1}

  defp sample_submission(opts \\ []) do
    rec_len = Keyword.get(opts, :record_length, 100)
    proc_date = ~D[2026-12-10]

    rec = %Record{
      destination_sort_code: "107999",
      destination_account_number: "88837491",
      transaction_code: "Z5",
      originating_sort_code: "089999",
      originating_account_number: "66374958",
      amount: 50_000,
      originator_name: "NORTHERN VCT PLC",
      reference: "DIV2026-0001",
      destination_name: "JANE SMITH",
      processing_date: if(rec_len == 106, do: proc_date, else: nil)
    }

    file = %BacsFile{
      hdr1: %HDR1{
        file_identifier: HDR1.default_file_identifier("123456"),
        file_set_id: "260001",
        sequence_number: 1,
        creation_date: ~D[2026-12-07]
      },
      hdr2: HDR2.for_record_length(rec_len),
      uhl1: %UHL1{
        processing_date: if(rec_len == 100, do: proc_date, else: nil),
        work_code: if(rec_len == 106, do: "4 MULTI", else: "1 DAILY")
      },
      records: [rec]
    }

    %Submission{
      vol1: %VOL1{serial_number: "260001", sun: "123456"},
      files: [file],
      line_ending: Keyword.get(opts, :line_ending, :crlf)
    }
  end

  for le <- [:crlf, :lf, :none] do
    test "auto-detects and round-trips #{le} wire encoding" do
      sub = sample_submission(line_ending: unquote(le))
      {:ok, bin} = Generator.generate(sub, contra: :auto, line_ending: unquote(le))

      if unquote(le) == :none do
        # 7 labels * 80 bytes + 2 records (1 payout + 1 contra) * 100 bytes = 760 bytes
        assert byte_size(bin) == 760
      end

      assert {:ok, parsed} = Parser.parse(bin, require_balanced: true)
      assert parsed.line_ending == unquote(le)
      assert length(Submission.payments(parsed)) == 1
      assert length(Submission.contras(parsed)) == 1

      # Exact byte-for-byte round-trip
      assert {:ok, ^bin} = Generator.generate(parsed)
    end
  end

  test "parses files without a trailing newline after UTL1" do
    {:ok, bin} =
      Generator.generate(sample_submission(),
        contra: :auto,
        line_ending: :lf,
        trailing_newline: false
      )

    refute String.ends_with?(bin, "\n")
    assert {:ok, parsed} = Parser.parse(bin, require_balanced: true)
    assert parsed.line_ending == :lf
  end

  test "parses multi-file volume (dividend batch + redemption batch)" do
    sub = sample_submission()
    file1 = hd(sub.files)

    file2 = %BacsFile{
      file1
      | hdr1: %HDR1{
          file1.hdr1
          | file_identifier: HDR1.default_file_identifier("123456", suffix: "2"),
            sequence_number: 2
        },
        uhl1: %UHL1{file1.uhl1 | file_number: 2},
        records: [%Record{hd(file1.records) | transaction_code: "99", reference: "REDEMP-0001"}]
    }

    multi = %Submission{sub | files: [file1, file2]}
    {:ok, bin} = Generator.generate(multi, contra: :auto, line_ending: :none)

    # VOL1 (80) + 2 * (6 labels * 80 + 2 * 100) = 80 + 1360 = 1440 bytes
    assert byte_size(bin) == 1440

    assert {:ok, parsed} = Parser.parse(bin, require_balanced: true)
    assert length(parsed.files) == 2
    assert Submission.summary(parsed).payment_count == 2
    assert Submission.summary(parsed).contra_count == 2
    assert Submission.summary(parsed).credit_total == 100_000
  end

  test "reports exact line, record_index, and byte_offset on malformed record" do
    {:ok, bin} = Generator.generate(sample_submission(), contra: :auto, line_ending: :lf)
    # 4 header lines * (80 + 1) = 324 bytes before record 1
    corrupted =
      binary_part(bin, 0, 324) <>
        "ABCDEF" <>
        binary_part(bin, 330, byte_size(bin) - 330)

    assert {:error, %Error{} = err} = Parser.parse(corrupted)
    assert err.reason == :invalid_sort_code
    assert err.record_type == :record
    assert err.line == 5
    assert err.record_index == 1
    assert err.byte_offset == 324
  end

  test "rejects mixed line endings, trailing data, missing EOF1, and non-binary input" do
    {:ok, bin} = Generator.generate(sample_submission(), contra: :auto, line_ending: :crlf)
    assert {:error, %Error{reason: :invalid_line_ending}} = Parser.parse(bin, line_ending: :lf)
    assert {:error, %Error{reason: :trailing_data}} = Parser.parse(bin <> "GARBAGE")
    assert {:error, %Error{reason: :unexpected_eof}} = Parser.parse(binary_part(bin, 0, 400))
    assert {:error, %Error{reason: :invalid_format}} = Parser.parse(12_345)
    assert {:error, %Error{reason: :invalid_line_ending}} = Parser.parse(bin, line_ending: :cr)

    # VOL1 alone with no HDR1
    assert {:error, %Error{reason: :empty_submission}} = Parser.parse(binary_part(bin, 0, 80))
  end

  test "parse_file/2 returns structured :file_error for missing files" do
    assert {:error, %Error{reason: :file_error, details: %{posix: :enoent}}} =
             Parser.parse_file("/nonexistent/path/does_not_exist.std18")
  end

  @tag :tmp_dir
  test "stream_file/2 streams events across tiny 17-byte chunk boundaries for all encodings", %{
    tmp_dir: tmp_dir
  } do
    for {le, rec_len} <- [{:crlf, 100}, {:lf, 100}, {:none, 100}, {:none, 106}] do
      path = Path.join(tmp_dir, "stream_#{le}_#{rec_len}.std18")
      sub = sample_submission(line_ending: le, record_length: rec_len)
      :ok = Generator.write_file(sub, path, contra: :auto, line_ending: le)

      events = path |> Parser.stream_file(chunk_size: 17) |> Enum.to_list()
      tags = Enum.map(events, &elem(&1, 0))
      assert tags == [:vol1, :hdr1, :hdr2, :uhl1, :record, :record, :eof1, :eof2, :utl1]

      {:record, rec1, 1} = Enum.at(events, 4)
      {:record, rec2, 2} = Enum.at(events, 5)
      assert rec1.transaction_code == "Z5"
      assert Record.contra?(rec2)
    end
  end

  @tag :tmp_dir
  test "stream_file/2 emits {:error, %Error{}} and halts cleanly on corruption or missing file",
       %{
         tmp_dir: tmp_dir
       } do
    assert [{:error, %Error{reason: :file_error}}] =
             "/nonexistent/missing.std18" |> Parser.stream_file() |> Enum.to_list()

    path = Path.join(tmp_dir, "truncated.std18")
    {:ok, bin} = Generator.generate(sample_submission(), contra: :auto, line_ending: :none)
    File.write!(path, binary_part(bin, 0, 350))

    events = path |> Parser.stream_file(chunk_size: 32) |> Enum.to_list()
    assert {:error, %Error{reason: :unexpected_eof}} = List.last(events)
  end
end
