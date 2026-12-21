Concurrent test runner.

Build (requires [Zig](https://ziglang.org/) 0.17):
```sh
zig build
```

CLI usage:
```sh
./zig-out/bin/test_runner [tests_dir] [timeout_in_seconds] [concurrency] [...argv]

# run test for ../python3 generated tests
cd ../python3
python3 generate_tests.py
../test_runner/zig-out/bin/test_runner .tests 3 8 python3 target.py
```
