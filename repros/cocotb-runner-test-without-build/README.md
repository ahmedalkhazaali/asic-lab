# cocotb: `Runner.test()` without `Runner.build()`

`Runner.__init__` says it supports "running test() independently of build()", and the `build_dir` docs say it
defaults to `sim_build` "if build() has not been called". Since cocotb commit `87eaafcc` (after 2.1.0), a fresh
runner fails before starting the simulator, even when `hdl_toplevel_lang` is given:

```
AttributeError: 'Icarus' object has no attribute '_vhdl_sources'
```

(On `769c406b` the missing attribute is `_sources`; same cause.)

Upstream issue: [cocotb#5979](https://github.com/cocotb/cocotb/issues/5979), opened by another user. A maintainer
replied that this flow is not supported right now and "needs design work, not quick hacks": `build()` would return
build objects that are passed to `test()`.

The branch [`fix-runner-test-without-build`](https://github.com/ahmedalkhazaali/cocotb/tree/fix-runner-test-without-build)
on my fork is a local workaround with a regression test. It is the quick kind of fix, so it is not going upstream.
Until the runner is redesigned, calling `build()` on the same runner before `test()` avoids the error.

The [workflow](../../.github/workflows/cocotb-runner-fix.yml) runs the regression test on both, when started by hand.
The workaround must pass, and upstream master must fail with this `AttributeError`; any other result there is an error.
