defmodule Sketch.SettlementTest do
  use ExUnit.Case, async: true

  alias Sketch.Margin
  alias Sketch.Settlement

  @entry Decimal.new("100000")

  defp long_pos(overrides \\ %{}) do
    Map.merge(
      %{stake: 100_000, size: 1_000_000, leverage: 10, entry_price: @entry},
      overrides
    )
  end

  defp short_pos(overrides \\ %{}) do
    Map.merge(
      %{stake: 100_000, size: 1_000_000, leverage: 10, entry_price: @entry},
      overrides
    )
  end

  describe "calculate_zero_sum_pnl/3" do
    test "no price change = zero PnL" do
      result = Settlement.calculate_zero_sum_pnl(long_pos(), short_pos(), @entry)

      assert result.long_pnl == 0
      assert result.short_pnl == 0
    end

    test "price up: long wins, short loses" do
      result = Settlement.calculate_zero_sum_pnl(long_pos(), short_pos(), Decimal.new("110000"))

      assert result.long_pnl > 0
      assert result.short_pnl < 0
      assert result.long_pnl + result.short_pnl == 0
    end

    test "price down: short wins, long loses" do
      result = Settlement.calculate_zero_sum_pnl(long_pos(), short_pos(), Decimal.new("90000"))

      assert result.long_pnl < 0
      assert result.short_pnl > 0
      assert result.long_pnl + result.short_pnl == 0
    end

    test "long profit capped at short's stake" do
      # 50% price increase on 10x = 500% gain, but capped at short's 100k stake
      result = Settlement.calculate_zero_sum_pnl(long_pos(), short_pos(), Decimal.new("150000"))

      assert result.long_pnl == 100_000
      assert result.short_pnl == -100_000
    end

    test "short profit capped at long's stake" do
      # 50% price drop on 10x = 500% loss for long, capped at long's 100k stake
      result = Settlement.calculate_zero_sum_pnl(long_pos(), short_pos(), Decimal.new("50000"))

      assert result.long_pnl == -100_000
      assert result.short_pnl == 100_000
    end

    test "asymmetric stakes" do
      long = long_pos(%{stake: 200_000})
      short = short_pos(%{stake: 50_000})

      # 10% up: raw long pnl = 100k, capped at short's 50k
      result = Settlement.calculate_zero_sum_pnl(long, short, Decimal.new("110000"))

      assert result.long_pnl == 50_000
      assert result.short_pnl == -50_000
    end

    test "always zero-sum" do
      prices = [
        Decimal.new("80000"),
        Decimal.new("95000"),
        Decimal.new("100000"),
        Decimal.new("105000"),
        Decimal.new("120000"),
        Decimal.new("200000")
      ]

      for price <- prices do
        result = Settlement.calculate_zero_sum_pnl(long_pos(), short_pos(), price)
        assert result.long_pnl + result.short_pnl == 0, "Not zero-sum at price #{price}"
      end
    end

    test "fractional PnL floors identically to Margin.unrealized_pnl/5" do
      entry = Decimal.new("4")
      exit = Decimal.new("5")

      # 25% gain on size 3 = 0.75 — floors to 0 in both engines.
      assert Margin.unrealized_pnl(entry, exit, :long, 3, 100) ==
               Settlement.calculate_zero_sum_pnl(
                 %{stake: 100, size: 3, entry_price: entry, leverage: 1},
                 %{stake: 100, size: 3, entry_price: entry, leverage: 1},
                 exit
               ).long_pnl
    end

    test "mismatched pair sizes raise instead of settling wrong" do
      assert_raise ArgumentError, ~r/size mismatch/, fn ->
        Settlement.calculate_zero_sum_pnl(
          long_pos(%{size: 1_000_000}),
          short_pos(%{size: 500_000}),
          @entry
        )
      end
    end
  end

  describe "calculate_payouts/5" do
    test "no fees, no PnL" do
      result =
        Settlement.calculate_payouts(long_pos(), short_pos(), 0, 0, fee_rate: Decimal.new("0"))

      assert result.long_payout == 100_000
      assert result.short_payout == 100_000
      assert result.total_fees == 0
    end

    test "trading fee split equally" do
      # 0.1% fee on 200k total = 200 total, 100 each
      result =
        Settlement.calculate_payouts(long_pos(), short_pos(), 0, 0, fee_rate: Decimal.new("0.001"))

      assert result.long_fee == 100
      assert result.short_fee == 100
      assert result.long_payout == 99_900
      assert result.short_payout == 99_900
    end

    test "liquidation fee on losing side" do
      result =
        Settlement.calculate_payouts(long_pos(), short_pos(), -50_000, 50_000,
          fee_rate: Decimal.new("0.001"),
          liquidation_fee_rate: Decimal.new("0.005"),
          trigger: :liquidation
        )

      # Long is losing: pays half trading fee + liquidation fee
      # Trading fee: 200 total, 100 each
      # Liq fee: 0.5% of 100k = 500 on long (loser)
      assert result.long_fee == 600
      assert result.short_fee == 100

      # Long: 100k - 50k - 600 = 49_400
      assert result.long_payout == 49_400
      # Short: 100k + 50k - 100 = 149_900
      assert result.short_payout == 149_900
    end

    test "payout floors at zero" do
      # Total loss: long loses everything
      result =
        Settlement.calculate_payouts(long_pos(), short_pos(), -100_000, 100_000,
          fee_rate: Decimal.new("0.001")
        )

      assert result.long_payout == 0
    end

    test "fee on a cleaned-out loser is clamped to what is collectible" do
      # Long loses its entire stake — a fee taken from a zero balance
      # is phantom revenue. payouts + fees must conserve the stakes.
      result =
        Settlement.calculate_payouts(long_pos(), short_pos(), -100_000, 100_000,
          fee_rate: Decimal.new("0.10")
        )

      assert result.long_fee == 0
      assert result.long_payout == 0
      assert result.short_fee == 10_000

      assert result.long_payout + result.short_payout + result.total_fees == 200_000
    end
  end

  describe "settle_pair/4" do
    test "combines PnL and payout calculation" do
      # 5% move so short still has some payout left
      result =
        Settlement.settle_pair(long_pos(), short_pos(), Decimal.new("105000"),
          fee_rate: Decimal.new("0.001")
        )

      assert result.long_pnl > 0
      assert result.short_pnl < 0
      assert result.long_pnl + result.short_pnl == 0
      assert result.exit_price == Decimal.new("105000")
      assert result.long_payout > 0
      assert result.short_payout > 0
      assert result.total_fees > 0
    end

    test "at entry price, only fees reduce payouts" do
      result =
        Settlement.settle_pair(long_pos(), short_pos(), @entry, fee_rate: Decimal.new("0.001"))

      assert result.long_pnl == 0
      assert result.short_pnl == 0
      assert result.long_payout == 99_900
      assert result.short_payout == 99_900
    end
  end

  describe "settle_batch/3" do
    test "settles multiple pairs" do
      pairs = [
        {long_pos(), short_pos()},
        {long_pos(%{stake: 50_000, size: 500_000}), short_pos(%{stake: 50_000, size: 500_000})}
      ]

      batch = Settlement.settle_batch(pairs, Decimal.new("110000"), fee_rate: Decimal.new("0"))

      assert batch.settled_count == 2
      assert batch.total_volume == 300_000
      assert length(batch.results) == 2
    end

    test "empty batch" do
      batch = Settlement.settle_batch([], @entry)

      assert batch.settled_count == 0
      assert batch.total_volume == 0
      assert batch.results == []
    end
  end
end
