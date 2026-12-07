defmodule Bacs18.PropertyTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Bacs18.{
    Charset,
    Generator,
    JulianDate,
    Parser,
    Record,
    Submission,
    TransactionCode,
    Validator
  }

  alias Bacs18.File, as: BacsFile
  alias Bacs18.Labels.{HDR1, HDR2, UHL1, VOL1}

  @bacs_chars Enum.to_list(?A..?Z) ++ Enum.to_list(?0..?9) ++ [?\s, ?&, ?-, ?/, ?.]

  defp digits_gen(len) do
    StreamData.string(?0..?9, length: len)
  end

  defp bacs_text_gen(max_len) do
    StreamData.map(
      StreamData.string(@bacs_chars, min_length: 0, max_length: max_len),
      &Charset.trim_trailing_spaces/1
    )
  end

  defp non_blank_bacs_gen(max_len) do
    StreamData.filter(bacs_text_gen(max_len), &(&1 != ""))
  end

  defp date_gen do
    StreamData.map(StreamData.integer(0..25_000), fn offset ->
      Date.add(~D[2000-01-01], offset)
    end)
  end

  defp record_gen(record_length) do
    gen all(
          dest_sc <- digits_gen(6),
          dest_acct <- digits_gen(8),
          orig_sc <- digits_gen(6),
          orig_acct <- digits_gen(8),
          acct_type <- StreamData.member_of(["0", "1", "2", "3", "4", "5", " "]),
          tx_code <- StreamData.member_of(TransactionCode.all()),
          free_fmt <- StreamData.string(@bacs_chars, length: 4),
          amount <-
            if(TransactionCode.auddis?(tx_code),
              do: StreamData.constant(0),
              else: StreamData.integer(1..10_000_000_000)
            ),
          orig_name <- bacs_text_gen(18),
          ref <-
            StreamData.filter(bacs_text_gen(18), fn r ->
              r != "CONTRA" and not String.starts_with?(r, "CONTRA ")
            end),
          dest_name <- bacs_text_gen(18),
          proc_date <-
            if(record_length == 106, do: date_gen(), else: StreamData.constant(nil))
        ) do
      %Record{
        destination_sort_code: dest_sc,
        destination_account_number: dest_acct,
        account_type: acct_type,
        transaction_code: tx_code,
        originating_sort_code: orig_sc,
        originating_account_number: orig_acct,
        free_format: free_fmt,
        amount: amount,
        originator_name: orig_name,
        reference: ref,
        destination_name: dest_name,
        processing_date: proc_date
      }
    end
  end

  property "JulianDate round-trips every date in 1970..2069" do
    check all(
            date <- StreamData.map(StreamData.integer(0..36_524), &Date.add(~D[1970-01-01], &1))
          ) do
      assert {:ok, encoded} = JulianDate.encode(date)
      assert byte_size(encoded) == 6
      assert {:ok, ^date} = JulianDate.parse(encoded)
    end
  end

  property "Charset.sanitise/2 always yields a valid Bacs Standard 18 binary within max_length" do
    check all(
            input <- StreamData.string(:printable, max_length: 80),
            max_len <- StreamData.integer(0..36)
          ) do
      out = Charset.sanitise(input, max_length: max_len)
      assert Charset.valid?(out)
      assert byte_size(out) <= max_len
    end
  end

  property "generated submissions have exact byte sizes, balance under contra: :auto, and round-trip" do
    check all(
            record_length <- StreamData.member_of([100, 106]),
            line_ending <- StreamData.member_of([:crlf, :lf, :none]),
            trailing? <- StreamData.boolean(),
            sun <- digits_gen(6),
            serial <-
              StreamData.filter(non_blank_bacs_gen(6), &(not Charset.all_zeros?(&1))),
            creation_date <- date_gen(),
            proc_date <- date_gen(),
            records <-
              StreamData.list_of(record_gen(record_length), min_length: 0, max_length: 12),
            max_runs: 75
          ) do
      file = %BacsFile{
        hdr1: %HDR1{
          file_identifier: HDR1.default_file_identifier(sun),
          file_set_id: serial,
          creation_date: creation_date
        },
        hdr2: HDR2.for_record_length(record_length),
        uhl1: %UHL1{
          processing_date: if(record_length == 100, do: proc_date, else: nil),
          work_code: if(record_length == 106, do: "4 MULTI", else: "1 DAILY")
        },
        records: records
      }

      sub = %Submission{
        vol1: %VOL1{serial_number: serial, sun: sun},
        files: [file],
        line_ending: line_ending
      }

      {:ok, prepared} = Generator.prepare(sub, contra: :auto)

      {:ok, bin} =
        Generator.generate(prepared, line_ending: line_ending, trailing_newline: trailing?)

      total_recs = length(hd(prepared.files).records)

      eol_size =
        case line_ending do
          :crlf -> 2
          :lf -> 1
          :none -> 0
        end

      line_count = 7 + total_recs

      eol_count =
        if line_ending == :none, do: 0, else: if(trailing?, do: line_count, else: line_count - 1)

      expected_bytes = 7 * 80 + total_recs * record_length + eol_count * eol_size
      assert byte_size(bin) == expected_bytes

      assert {:ok, parsed} = Parser.parse(bin, require_balanced: true, check_block_count: :strict)
      assert parsed == prepared
      assert :ok == Validator.validate(parsed, require_balanced: true, check_block_count: :strict)

      assert {:ok, ^bin} =
               Generator.generate(parsed, line_ending: line_ending, trailing_newline: trailing?)
    end
  end
end
