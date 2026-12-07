# cocotb: `Runner.test()` without `Runner.build()`

`Runner.__init__` says it supports "running test() independently of build()", and the `build_dir` docs say it
defaults to `sim_build` "if build() has not been called". Since cocotb commit `87eaafcc` (after 2.1.0), a fresh
runner fails before starting the simulator, even when `hdl_toplevel_lang` is given:

```
AttributeError: 'Icarus' object has no attribute '_vhdl_sources'
```

Fix and regression test: branch [`fix-runner-test-without-build`](https://github.com/ahmedalkhazaali/cocotb/tree/fix-runner-test-without-build).
CI here runs the new test against upstream master (expected to fail) and the fix branch (expected to pass).
