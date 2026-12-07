# Run with: mix run bench/codec_bench.exs
#
# Benchmarks single-call latency and memory allocation across fixed-width
# Bacs Standard 18 binary codecs and primitive helpers.

alias Bacs18.{Charset, JulianDate, Record}
alias Bacs18.Labels.{HDR1, UHL1, UTL1, VOL1}

rec_100 = %Record{
  destination_sort_code: "107999",
  destination_account_number: "88837491",
  account_type: "0",
  transaction_code: "Z5",
  originating_sort_code: "089999",
  originating_account_number: "66374958",
  free_format: "0000",
  amount: 125_050,
  originator_name: "NORTHERN VCT PLC",
  reference: "DIV2026-000001",
  destination_name: "JANE SMITH"
}

rec_106 = %Record{rec_100 | processing_date: ~D[2026-12-15]}

{:ok, raw_100} = Record.encode(rec_100)
{:ok, raw_106} = Record.encode(rec_106)

{:ok, raw_vol1} = VOL1.encode(%VOL1{serial_number: "260042", sun: "123456"})

{:ok, raw_hdr1} =
  HDR1.encode(%HDR1{
    file_identifier: HDR1.default_file_identifier("123456"),
    file_set_id: "260042",
    creation_date: ~D[2026-12-07],
    expiration_date: ~D[2026-12-14],
    system_code: "BACS18"
  })

{:ok, raw_uhl1} = UHL1.encode(%UHL1{processing_date: ~D[2026-12-15], file_number: 1})

{:ok, raw_utl1} =
  UTL1.encode(%UTL1{
    debit_total: 125_050_000,
    credit_total: 125_050_000,
    debit_count: 1,
    credit_count: 1_000
  })

Benchee.run(
  %{
    "Record.parse/1 - 100-byte (strict)" => fn ->
      Record.parse(raw_100)
    end,
    "Record.parse/2 - 100-byte (strict: false)" => fn ->
      Record.parse(raw_100, strict: false)
    end,
    "Record.parse/1 - 106-byte multi-day" => fn ->
      Record.parse(raw_106)
    end,
    "Record.encode/1 - 100-byte" => fn ->
      Record.encode(rec_100)
    end,
    "Record.encode/1 - 106-byte multi-day" => fn ->
      Record.encode(rec_106)
    end,
    "VOL1.parse/1 - 80-byte" => fn ->
      VOL1.parse(raw_vol1)
    end,
    "HDR1.parse_hdr1/1 - 80-byte" => fn ->
      HDR1.parse_hdr1(raw_hdr1)
    end,
    "UHL1.parse/1 - 80-byte" => fn ->
      UHL1.parse(raw_uhl1)
    end,
    "UTL1.parse/1 - 80-byte" => fn ->
      UTL1.parse(raw_utl1)
    end,
    "JulianDate.parse/1 - bYYDDD" => fn ->
      JulianDate.parse(" 26349")
    end,
    "JulianDate.encode/1 - Date" => fn ->
      JulianDate.encode(~D[2026-12-15])
    end,
    "Charset.valid?/1 - 18 bytes" => fn ->
      Charset.valid?("NORTHERN VCT PLC  ")
    end,
    "Charset.sanitise/2 - Unicode name" => fn ->
      Charset.sanitise("Renée O'Connor-Smith", max_length: 18)
    end
  },
  warmup: 1,
  time: 3,
  memory_time: 1,
  print: [fast_warning: false]
)
