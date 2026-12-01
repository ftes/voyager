defmodule Voyager.E2E.TimingFormatter do
  @moduledoc """
  Trial only: per test, the wall time from `test_started` to `test_finished`
  (which ExUnit sends after the `on_exit` callbacks), ExUnit's own time (test
  and setup, no `on_exit`), and the VM's state at the test's end. Writes TSV to
  `test-results/timing.tsv` and prints it at the suite's end.
  """
  use GenServer

  @impl true
  def init(_opts) do
    {:ok, %{t0: now(), started: %{}, rows: [], modules: %{}}}
  end

  @impl true
  def handle_cast({:suite_started, _opts}, state), do: {:noreply, %{state | t0: now()}}

  def handle_cast({:module_started, %ExUnit.TestModule{name: m}}, state),
    do: {:noreply, put_in(state.modules[m], {now(), nil})}

  def handle_cast({:module_finished, %ExUnit.TestModule{name: m}}, state) do
    {start, _} = Map.get(state.modules, m, {now(), nil})
    {:noreply, put_in(state.modules[m], {start, now()})}
  end

  def handle_cast({:test_started, %ExUnit.Test{} = test}, state),
    do: {:noreply, put_in(state.started[{test.module, test.name}], now())}

  def handle_cast({:test_finished, %ExUnit.Test{} = test}, state) do
    finished = now()
    started = Map.get(state.started, {test.module, test.name}, finished)
    wall = finished - started
    exunit = div(test.time, 1000)

    row = [
      inspect(test.module),
      to_string(test.name),
      started - state.t0,
      finished - state.t0,
      wall,
      exunit,
      wall - exunit,
      outcome(test.state),
      length(Process.list()),
      handback_queue(),
      stdio_alive()
    ]

    {:noreply, %{state | rows: [row | state.rows]}}
  end

  def handle_cast({:suite_finished, _times}, state) do
    header =
      ~w(module test start_ms end_ms wall_ms exunit_ms on_exit_ms outcome procs handback_q stdio_alive)

    rows = Enum.reverse(state.rows)

    modules =
      for {m, {s, f}} <- state.modules,
          do: ["MODULE", inspect(m), s - state.t0, (f || now()) - state.t0]

    tsv =
      Enum.map_join([header | rows] ++ modules, "", fn r -> Enum.join(r, "\t") <> "\n" end)

    File.mkdir_p!("test-results")
    File.write!("test-results/timing.tsv", tsv)
    IO.write(Enum.map_join(String.split(tsv, "\n", trim: true), "", &"PWTIME\t#{&1}\n"))
    {:noreply, state}
  end

  def handle_cast(_event, state), do: {:noreply, state}

  defp now, do: System.monotonic_time(:millisecond)

  defp outcome(nil), do: "passed"
  defp outcome({tag, _}), do: to_string(tag)

  defp handback_queue do
    case Process.whereis(Playwright.Test.Stdio.HandBack) do
      nil -> -1
      pid -> elem(Process.info(pid, :message_queue_len) || {nil, -1}, 1)
    end
  end

  defp stdio_alive do
    Enum.count(Process.list(), fn pid ->
      match?(
        {:current_function, {Playwright.Test.Stdio, _, _}},
        Process.info(pid, :current_function)
      )
    end)
  end
end
