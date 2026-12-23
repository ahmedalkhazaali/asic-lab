# cocotb: `Runner.test()` without `Runner.build()`

`Runner.__init__` says it supports "running test() independently of build()", and the `build_dir` docs say it
defaults to `sim_build` "if build() has not been called". Since cocotb commit `87eaafcc` (after 2.1.0), a fresh
runner fails before starting the simulator, even when `hdl_toplevel_lang` is given:

```
AttributeError: 'Icarus' object has no attribute '_vhdl_sources'
```

(On `769c406b` the missing attribute is `_sources`; same cause.)

Fix and regression test: branch [`fix-runner-test-without-build`](https://github.com/ahmedalkhazaali/cocotb/tree/fix-runner-test-without-build).
CI here runs the new test weekly on both. The fix branch must pass. Upstream master must fail with this
`AttributeError`: the job goes red if the test starts passing there (time to retire the check) or fails some other way.
