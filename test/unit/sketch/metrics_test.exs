defmodule Sketch.MetricsTest do
  use ExUnit.Case, async: true

  alias Sketch.Metrics

  defp position(overrides \\ %{}) do
    Map.merge(
      %{
        side: :long,
        stake: 100_000,
        size: 1_000_000,
        leverage: 10,
        trader_id: "trader_1"
      },
      overrides
    )
  end

  describe "new/1" do
    test "creates empty metrics" do
      m = Metrics.new()
      assert m.total_open_interest == 0
      assert m.total_positions == 0
      assert m.calculated_at != nil
    end
  end

  describe "calculate/2" do
    test "single position" do
      m = Metrics.calculate([position()])

      assert m.total_open_interest == 1_000_000
      assert m.long_open_interest == 1_000_000
      assert m.short_open_interest == 0
      assert m.open_interest_imbalance == 1_000_000
      assert m.total_stake_held == 100_000
      assert m.average_leverage == 10.0
      assert m.total_positions == 1
      assert m.unique_traders == 1
      assert m.largest_position_notional == 1_000_000
    end

    test "mixed positions" do
      positions = [
        position(%{side: :long, size: 1_000_000, stake: 100_000, trader_id: "t1"}),
        position(%{side: :short, size: 500_000, stake: 50_000, trader_id: "t2"})
      ]

      m = Metrics.calculate(positions)

      assert m.long_open_interest == 1_000_000
      assert m.short_open_interest == 500_000
      assert m.total_open_interest == 1_500_000
      assert m.open_interest_imbalance == 500_000
      assert m.total_stake_held == 150_000
      assert m.unique_traders == 2
    end

    test "filters closed positions" do
      positions = [
        position(%{state: :open}),
        position(%{state: :closed, stake: 50_000, size: 500_000})
      ]

      m = Metrics.calculate(positions)
      assert m.total_positions == 1
    end

    test "counts at-risk and critical positions" do
      positions = [
        position(%{stake_ratio: 30.0}),
        position(%{stake_ratio: 1.3, trader_id: "t2"}),
        position(%{stake_ratio: 1.05, trader_id: "t3"})
      ]

      m = Metrics.calculate(positions)
      assert m.at_risk_positions == 2
      assert m.critical_positions == 1
    end

    test "passes liquidation count" do
      m = Metrics.calculate([position()], liquidations_last_minute: 42)
      assert m.liquidations_last_minute == 42
    end

    test "empty positions" do
      m = Metrics.calculate([])
      assert m.total_positions == 0
      assert m.average_leverage == 0.0
    end
  end

  describe "healthy?/1" do
    test "healthy platform" do
      m = %Metrics{
        critical_positions: 0,
        liquidations_last_minute: 5,
        at_risk_positions: 0,
        total_positions: 100
      }

      assert Metrics.healthy?(m) == true
    end

    test "unhealthy: critical positions" do
      m = %Metrics{
        critical_positions: 1,
        liquidations_last_minute: 0,
        at_risk_positions: 1,
        total_positions: 100
      }

      assert Metrics.healthy?(m) == false
    end

    test "unhealthy: too many liquidations" do
      m = %Metrics{
        critical_positions: 0,
        liquidations_last_minute: 15,
        at_risk_positions: 0,
        total_positions: 100
      }

      assert Metrics.healthy?(m) == false
    end

    test "healthy: zero positions" do
      m = %Metrics{critical_positions: 0, liquidations_last_minute: 0, total_positions: 0}
      assert Metrics.healthy?(m) == true
    end
  end

  describe "circuit_breaker_warning?/1" do
    test "no warning when healthy" do
      m = %Metrics{
        critical_positions: 0,
        liquidations_last_minute: 5,
        at_risk_positions: 5,
        total_positions: 100
      }

      assert Metrics.circuit_breaker_warning?(m) == false
    end

    test "warning: critical positions" do
      m = %Metrics{
        critical_positions: 1,
        liquidations_last_minute: 0,
        at_risk_positions: 0,
        total_positions: 100
      }

      assert Metrics.circuit_breaker_warning?(m) == true
    end

    test "warning: high liquidation rate" do
      m = %Metrics{
        critical_positions: 0,
        liquidations_last_minute: 10,
        at_risk_positions: 0,
        total_positions: 100
      }

      assert Metrics.circuit_breaker_warning?(m) == true
    end
  end

  describe "should_trip_circuit_breaker?/1" do
    test "should trip: many critical" do
      m = %Metrics{
        critical_positions: 15,
        liquidations_last_minute: 0,
        at_risk_positions: 0,
        total_positions: 100
      }

      assert Metrics.should_trip_circuit_breaker?(m) == true
    end

    test "should trip: liquidation cascade" do
      m = %Metrics{
        critical_positions: 0,
        liquidations_last_minute: 50,
        at_risk_positions: 0,
        total_positions: 100
      }

      assert Metrics.should_trip_circuit_breaker?(m) == true
    end

    test "should trip: majority at risk" do
      m = %Metrics{
        critical_positions: 0,
        liquidations_last_minute: 0,
        at_risk_positions: 60,
        total_positions: 100
      }

      assert Metrics.should_trip_circuit_breaker?(m) == true
    end

    test "should not trip: below thresholds" do
      m = %Metrics{
        critical_positions: 5,
        liquidations_last_minute: 20,
        at_risk_positions: 20,
        total_positions: 100
      }

      assert Metrics.should_trip_circuit_breaker?(m) == false
    end
  end

  describe "imbalance_percent/1" do
    test "all longs" do
      m = %Metrics{total_open_interest: 1_000_000, open_interest_imbalance: 1_000_000}
      assert Metrics.imbalance_percent(m) == 100.0
    end

    test "balanced" do
      m = %Metrics{total_open_interest: 1_000_000, open_interest_imbalance: 0}
      assert Metrics.imbalance_percent(m) == 0.0
    end

    test "no open interest" do
      m = %Metrics{total_open_interest: 0, open_interest_imbalance: 0}
      assert Metrics.imbalance_percent(m) == 0.0
    end
  end
end
