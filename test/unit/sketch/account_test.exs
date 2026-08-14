defmodule Sketch.AccountTest do
  use ExUnit.Case, async: true

  alias Sketch.Account
  alias Sketch.Limits

  @mark Decimal.new("100000")

  defp position(overrides \\ %{}) do
    Map.merge(
      %{
        side: :long,
        stake: 100_000,
        size: 1_000_000,
        leverage: 10,
        entry_price: Decimal.new("100000")
      },
      overrides
    )
  end

  describe "new/2" do
    test "creates empty account" do
      account = Account.new("trader_abc")
      assert account.trader_id == "trader_abc"
      assert account.total_stake == 0
      assert account.position_count == 0
    end
  end

  describe "recalculate/4" do
    test "single long position at mark" do
      account = Account.recalculate("t1", [position()], @mark)

      assert account.total_stake == 100_000
      assert account.unrealized_pnl == 0
      assert account.effective_stake == 100_000
      assert account.total_exposure == 1_000_000
      assert account.long_exposure == 1_000_000
      assert account.short_exposure == 0
      assert account.net_exposure == 1_000_000
      assert account.position_count == 1
      assert account.max_leverage_used == 10
    end

    test "long position with profit" do
      mark = Decimal.new("110000")
      account = Account.recalculate("t1", [position()], mark)

      # 10% gain on 1M size = 100k profit
      assert account.unrealized_pnl == 100_000
      assert account.effective_stake == 200_000
    end

    test "long position with loss" do
      mark = Decimal.new("95000")
      account = Account.recalculate("t1", [position()], mark)

      # 5% loss on 1M size = -50k
      assert account.unrealized_pnl == -50_000
      assert account.effective_stake == 50_000
    end

    test "mixed long and short positions" do
      positions = [
        position(%{side: :long, stake: 100_000, size: 1_000_000, leverage: 10}),
        position(%{side: :short, stake: 50_000, size: 500_000, leverage: 10})
      ]

      account = Account.recalculate("t1", positions, @mark)

      assert account.total_stake == 150_000
      assert account.long_exposure == 1_000_000
      assert account.short_exposure == 500_000
      assert account.net_exposure == 500_000
      assert account.total_exposure == 1_500_000
      assert account.position_count == 2
    end

    test "filters out closed positions" do
      positions = [
        position(%{state: :open}),
        position(%{state: :closed, stake: 50_000})
      ]

      account = Account.recalculate("t1", positions, @mark)
      assert account.position_count == 1
      assert account.total_stake == 100_000
    end

    test "empty positions" do
      account = Account.recalculate("t1", [], @mark)
      assert account.total_stake == 0
      assert account.position_count == 0
      assert account.max_leverage_used == 1
    end

    test "tracks max leverage" do
      positions = [
        position(%{leverage: 10}),
        position(%{leverage: 50, stake: 20_000, size: 1_000_000})
      ]

      account = Account.recalculate("t1", positions, @mark)
      assert account.max_leverage_used == 50
    end
  end

  describe "can_open_position?/3" do
    setup do
      limits = Limits.defaults()
      account = Account.recalculate("t1", [position()], @mark)
      %{limits: limits, account: account}
    end

    test "allows valid position", %{account: account, limits: limits} do
      params = %{stake: 50_000, leverage: 10, side: :short}
      assert Account.can_open_position?(account, params, limits) == :ok
    end

    test "rejects exceeding position count", %{limits: limits} do
      positions = for _ <- 1..10, do: position(%{stake: 10_000, size: 100_000})
      account = Account.recalculate("t1", positions, @mark)
      params = %{stake: 10_000, leverage: 10, side: :long}

      assert {:error, :max_positions_exceeded, _} =
               Account.can_open_position?(account, params, limits)
    end

    test "rejects exceeding exposure", %{account: account, limits: limits} do
      params = %{stake: 500_000, leverage: 1000, side: :long}

      assert {:error, :max_exposure_exceeded, _} =
               Account.can_open_position?(account, params, limits)
    end

    test "rejects exceeding max leverage", %{account: account, limits: limits} do
      # Use small stake so exposure check doesn't fire first
      params = %{stake: 1_000, leverage: 2000, side: :long}

      assert {:error, :max_leverage_exceeded, _} =
               Account.can_open_position?(account, params, limits)
    end

    test "rejects below min leverage", %{account: account, limits: limits} do
      params = %{stake: 10_000, leverage: 5, side: :long}

      assert {:error, :min_leverage_not_met, _} =
               Account.can_open_position?(account, params, limits)
    end

    test "rejects exceeding max stake", %{limits: limits} do
      # Use empty account so exposure check doesn't fire first
      # Position size check fires before stake check in the cond, so use
      # a leverage that keeps size within max_position_size
      account = Account.new("t1")

      limits =
        Sketch.Limits.update(limits,
          max_position_size: 100_000_000,
          max_exposure_per_user: 100_000_000
        )

      params = %{stake: 2_000_000, leverage: 10, side: :long}

      assert {:error, :max_stake_exceeded, _} =
               Account.can_open_position?(account, params, limits)
    end

    test "rejects below min stake", %{account: account, limits: limits} do
      params = %{stake: 500, leverage: 10, side: :long}

      assert {:error, :min_stake_not_met, _} =
               Account.can_open_position?(account, params, limits)
    end

    test "rejects stake above available balance", %{account: account, limits: limits} do
      # Setup account: 100k stake, 95k available above maintenance.
      # 100k stake × 10 leverage stays within size/exposure/leverage
      # limits, so only affordability can fire.
      params = %{stake: 100_000, leverage: 10, side: :long}

      assert {:error, :insufficient_available_stake, %{available: 95_000}} =
               Account.can_open_position?(account, params, limits)
    end
  end

  describe "health checks" do
    # Predicates compare effective_stake against the maintenance
    # requirement (0.5% of total_exposure) in integer space — the
    # display-rounded stake_ratio float never decides a liquidation.

    test "healthy account" do
      # maintenance = 5_000; equity 100k is 20x maintenance
      account = %Account{trader_id: "t1", effective_stake: 100_000, total_exposure: 1_000_000}
      assert Account.healthy?(account) == true
      assert Account.at_risk?(account) == false
      assert Account.should_liquidate?(account) == false
    end

    test "at-risk account" do
      # maintenance = 5_000; equity 6k is 1.2x maintenance
      account = %Account{trader_id: "t1", effective_stake: 6_000, total_exposure: 1_000_000}
      assert Account.healthy?(account) == false
      assert Account.at_risk?(account) == true
      assert Account.should_liquidate?(account) == false
    end

    test "liquidation account" do
      # equity 4k is below the 5k maintenance requirement
      account = %Account{trader_id: "t1", effective_stake: 4_000, total_exposure: 1_000_000}
      assert Account.healthy?(account) == false
      assert Account.at_risk?(account) == false
      assert Account.should_liquidate?(account) == true
    end

    test "zero equity with open exposure IS liquidatable" do
      # Fully bankrupt — the pre-fix predicate exempted exactly-0.0
      # ratios, leaving a dead-zone account nothing would act on.
      account = %Account{trader_id: "t1", effective_stake: 0, total_exposure: 1_000_000}
      assert Account.should_liquidate?(account) == true
    end

    test "empty account is not liquidatable" do
      account = %Account{trader_id: "t1", effective_stake: 0, total_exposure: 0}
      assert Account.should_liquidate?(account) == false
      assert Account.at_risk?(account) == false
      assert Account.healthy?(account) == false
    end

    test "one unit above maintenance does not liquidate" do
      # Regression: the display-rounded ratio used to collapse to 1.0
      # and flag accounts still (fractionally) above maintenance.
      account = %Account{trader_id: "t1", effective_stake: 5_001, total_exposure: 1_000_000}
      assert Account.should_liquidate?(account) == false
      assert Account.at_risk?(account) == true
    end

    test "recalculate derives available_stake as equity above maintenance" do
      account = Account.recalculate("t1", [position()], @mark)
      # effective 100k, maintenance 5k
      assert account.available_stake == 95_000
    end
  end
end
