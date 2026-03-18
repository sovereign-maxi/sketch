defmodule Sketch.ADLTest do
  use ExUnit.Case, async: true

  alias Sketch.ADL

  @entry Decimal.new("100000")

  defp position(overrides \\ %{}) do
    Map.merge(
      %{
        trader_id: "trader_1",
        position_id: "pos_1",
        side: :long,
        stake: 100_000,
        size: 1_000_000,
        leverage: 10,
        entry_price: @entry
      },
      overrides
    )
  end

  describe "rank/2" do
    test "ranks by ROE descending" do
      positions = [
        position(%{trader_id: "alice", position_id: "p1", stake: 100_000, size: 1_000_000}),
        position(%{
          trader_id: "bob",
          position_id: "p2",
          stake: 50_000,
          size: 500_000
        })
      ]

      # 10% price up: both have same % gain but equal ROE
      ranked = ADL.rank(positions, Decimal.new("110000"))

      assert length(ranked) == 2
      # Both have same ROE (100% on 10x leverage with 10% move)
      assert Enum.all?(ranked, &(&1.roe > 0))
    end

    test "excludes unprofitable positions" do
      positions = [
        position(%{trader_id: "alice", position_id: "p1", side: :long}),
        position(%{trader_id: "bob", position_id: "p2", side: :short})
      ]

      # Price goes up: long profits, short loses
      ranked = ADL.rank(positions, Decimal.new("110000"))

      assert length(ranked) == 1
      assert hd(ranked).trader_id == "alice"
    end

    test "higher ROE ranked first" do
      positions = [
        # Low leverage = lower ROE for same price move
        position(%{
          trader_id: "alice",
          position_id: "p1",
          stake: 100_000,
          size: 200_000,
          leverage: 2
        }),
        # High leverage = higher ROE
        position(%{
          trader_id: "bob",
          position_id: "p2",
          stake: 10_000,
          size: 1_000_000,
          leverage: 100
        })
      ]

      ranked = ADL.rank(positions, Decimal.new("110000"))

      assert length(ranked) == 2
      assert hd(ranked).trader_id == "bob"
    end

    test "no price change = empty ranking" do
      ranked = ADL.rank([position()], @entry)
      assert ranked == []
    end
  end

  describe "select/2" do
    test "selects from top until deficit covered" do
      ranked = [
        %{
          trader_id: "alice",
          position_id: "p1",
          side: :long,
          stake: 100_000,
          size: 1_000_000,
          pnl: 50_000,
          roe: 50.0
        },
        %{
          trader_id: "bob",
          position_id: "p2",
          side: :long,
          stake: 100_000,
          size: 1_000_000,
          pnl: 30_000,
          roe: 30.0
        }
      ]

      {selections, covered, remaining} = ADL.select(ranked, 40_000)

      # First position has 50k PnL, covers full 40k deficit
      assert length(selections) == 1
      assert covered == 40_000
      assert remaining == 0

      [{pos, amount}] = selections
      assert pos.trader_id == "alice"
      assert amount == 40_000
    end

    test "multiple positions needed" do
      ranked = [
        %{
          trader_id: "alice",
          position_id: "p1",
          side: :long,
          stake: 100_000,
          size: 1_000_000,
          pnl: 20_000,
          roe: 20.0
        },
        %{
          trader_id: "bob",
          position_id: "p2",
          side: :long,
          stake: 100_000,
          size: 1_000_000,
          pnl: 30_000,
          roe: 30.0
        }
      ]

      {selections, covered, remaining} = ADL.select(ranked, 40_000)

      assert length(selections) == 2
      assert covered == 40_000
      assert remaining == 0
    end

    test "insufficient positions leaves remaining" do
      ranked = [
        %{
          trader_id: "alice",
          position_id: "p1",
          side: :long,
          stake: 100_000,
          size: 1_000_000,
          pnl: 20_000,
          roe: 20.0
        }
      ]

      {selections, covered, remaining} = ADL.select(ranked, 50_000)

      assert length(selections) == 1
      assert covered == 20_000
      assert remaining == 30_000
    end

    test "zero deficit returns empty" do
      {selections, covered, remaining} = ADL.select([], 0)

      assert selections == []
      assert covered == 0
      assert remaining == 0
    end
  end

  describe "needed?/2" do
    test "needed when deficit exceeds fund" do
      assert ADL.needed?(10_000, 5_000) == true
    end

    test "not needed when fund covers deficit" do
      assert ADL.needed?(5_000, 10_000) == false
    end

    test "not needed when no deficit" do
      assert ADL.needed?(0, 10_000) == false
    end

    test "needed when fund is empty" do
      assert ADL.needed?(1_000, 0) == true
    end
  end
end
