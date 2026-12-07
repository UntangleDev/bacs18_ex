# Run with: mix run bench/throughput_bench.exs
#
# Benchmarks end-to-end Bacs Standard 18 file workloads at 10,000 VCT dividend
# payouts (~1 MB file):
#   1. Parse & constant-memory disk streaming (:none, :crlf, 100- & 106-byte)
#   2. Encoding (iodata vs flat binary, :preserve vs :auto contra) & VCT dividend runs
#      with and without Vocalink modulus checking (Modcheck) and charset sanitisation
#   3. Batch Vocalink modulus validation (sequential vs multi-scheduler concurrent)

alias Bacs18.{BankValidator, Dividend, Generator, Parser, Record, Submission}

# Warm up Modcheck's persistent_term Vocalink table before timing
_ = Modcheck.Table.default()

batch_size = 10_000

valid_accounts = [
  {"089999", "66374958"},
  {"107999", "88837491"},
  {"202959", "63748472"},
  {"938600", "42368003"},
  {"200915", "41011166"},
  {"180002", "00000190"},
  {"820000", "73688637"},
  {"309070", "12345668"},
  {"074456", "11104102"},
  {"000000", "12345678"}
]

payouts_ascii =
  valid_accounts
  |> Stream.cycle()
  |> Stream.with_index(1)
  |> Enum.take(batch_size)
  |> Enum.map(fn {{sc, acct}, idx} ->
    %{
      sort_code: sc,
      account_number: acct,
      name: "SHAREHOLDER #{idx}",
      amount: 10_000 + rem(idx * 37, 90_000),
      reference: "DIV26-#{String.pad_leading(Integer.to_string(idx), 6, "0")}"
    }
  end)

payouts_unicode =
  Enum.map(payouts_ascii, fn p ->
    %{p | name: "Renée O'Connor", reference: String.downcase(p.reference)}
  end)

payouts_multiday =
  payouts_ascii
  |> Enum.with_index()
  |> Enum.map(fn {p, i} ->
    Map.put(p, :processing_date, Date.add(~D[2026-12-14], rem(i, 3)))
  end)

base_params = [
  sun: "123456",
  serial_number: "260042",
  originating_sort_code: "089999",
  originating_account_number: "66374958",
  originator_name: "NORTHERN VCT PLC",
  processing_date: ~D[2026-12-15],
  creation_date: ~D[2026-12-07]
]

ascii_params = Keyword.put(base_params, :payouts, payouts_ascii)
unicode_params = Keyword.put(base_params, :payouts, payouts_unicode)

multiday_params =
  base_params
  |> Keyword.put(:processing_date, nil)
  |> Keyword.put(:payouts, payouts_multiday)

{:ok, sub_100, _} = Dividend.build(ascii_params, modulus_check: false, normalise_accounts: false)

{:ok, sub_106, _} =
  Dividend.build(multiday_params, modulus_check: false, normalise_accounts: false)

{:ok, bin_100_none} = Generator.generate(sub_100, line_ending: :none)
{:ok, bin_100_crlf} = Generator.generate(sub_100, line_ending: :crlf)
{:ok, bin_106_crlf} = Generator.generate(sub_106, line_ending: :crlf)

tmp_path =
  Path.join(System.tmp_dir!(), "bacs18_bench_#{System.unique_integer([:positive])}.std18")

File.write!(tmp_path, bin_100_crlf)

all_records = Submission.records(sub_100)
schedulers = System.schedulers_online()
chunk_size = max(1, div(length(all_records), schedulers))
record_chunks = Enum.chunk_every(all_records, chunk_size)

try do
  IO.puts(
    "\n=== Parse & Stream Throughput (#{batch_size} records; #{byte_size(bin_100_crlf)} bytes CRLF) ===\n"
  )

  Benchee.run(
    %{
      "parse/2 - 100B :none (validate: false)" => fn ->
        {:ok, _} = Parser.parse(bin_100_none, validate: false)
      end,
      "parse/2 - 100B :none (balanced check)" => fn ->
        {:ok, _} = Parser.parse(bin_100_none, require_balanced: true)
      end,
      "parse/2 - 100B :crlf (balanced check)" => fn ->
        {:ok, _} = Parser.parse(bin_100_crlf, require_balanced: true)
      end,
      "parse/2 - 106B :crlf multi-day" => fn ->
        {:ok, _} = Parser.parse(bin_106_crlf, require_balanced: true)
      end,
      "stream_file/2 - 100B :crlf sum pence" => fn ->
        tmp_path
        |> Parser.stream_file()
        |> Enum.reduce(0, fn
          {:record, rec, _idx}, acc ->
            if Record.contra?(rec), do: acc, else: acc + rec.amount

          _, acc ->
            acc
        end)
      end
    },
    warmup: 1,
    time: 3,
    memory_time: 1,
    print: [fast_warning: false]
  )

  IO.puts("\n=== Generation & VCT Dividend Run Throughput (#{batch_size} payouts) ===\n")

  Benchee.run(
    %{
      "generate_iodata/2 - 100B :crlf (:preserve)" => fn ->
        {:ok, _} = Generator.generate_iodata(sub_100, line_ending: :crlf)
      end,
      "generate/2 - 100B :crlf (:preserve)" => fn ->
        {:ok, _} = Generator.generate(sub_100, line_ending: :crlf)
      end,
      "generate/2 - 100B :crlf (contra: :auto)" => fn ->
        {:ok, _} = Generator.generate(sub_100, line_ending: :crlf, contra: :auto)
      end,
      "dividend_run/2 - no modcheck (raw ASCII)" => fn ->
        {:ok, _, _} =
          Dividend.generate(ascii_params, modulus_check: false, normalise_accounts: false)
      end,
      "dividend_run/2 - with Modcheck (Vocalink)" => fn ->
        {:ok, _, _} = Dividend.generate(ascii_params, modulus_check: true)
      end,
      "dividend_run/2 - Modcheck + UTF-8 sanitise" => fn ->
        {:ok, _, _} = Dividend.generate(unicode_params, modulus_check: true, sanitise: true)
      end
    },
    warmup: 1,
    time: 3,
    memory_time: 1,
    print: [fast_warning: false]
  )

  IO.puts(
    "\n=== Batch Vocalink Validation (#{batch_size} records; #{schedulers} schedulers online) ===\n"
  )

  Benchee.run(
    %{
      "validate_records/2 - sequential (1 proc)" => fn ->
        {:ok, _} = BankValidator.validate_records(all_records)
      end,
      "validate_records/2 - concurrent (#{schedulers} tasks)" => fn ->
        record_chunks
        |> Task.async_stream(
          fn chunk -> {:ok, _} = BankValidator.validate_records(chunk) end,
          max_concurrency: schedulers,
          ordered: false
        )
        |> Stream.run()
      end
    },
    warmup: 1,
    time: 3,
    print: [fast_warning: false]
  )
after
  File.rm(tmp_path)
end
