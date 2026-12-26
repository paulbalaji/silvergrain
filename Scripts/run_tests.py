"""Run the Python test files in parallel processes: run_tests.py [test_name ...]"""
from concurrent.futures import ProcessPoolExecutor, as_completed
import io
import os
from pathlib import Path
import sys
import time
import unittest


def run(name):
    start, stream = time.monotonic(), io.StringIO()
    result = unittest.TextTestRunner(stream, verbosity=2).run(unittest.defaultTestLoader.loadTestsFromName(name))
    # A file that runs and skips nothing has lost its tests.
    passed = result.wasSuccessful() and bool(result.testsRun or result.skipped)
    return passed, result.testsRun, len(result.skipped), time.monotonic() - start, stream.getvalue()


def main():
    names = sys.argv[1:] or sorted(path.stem for path in Path(__file__).parent.glob("test_*.py"))
    failed, tests, skipped = [], 0, 0
    with ProcessPoolExecutor(os.cpu_count()) as pool:
        jobs = {pool.submit(run, name): name for name in names}
        for job in as_completed(jobs):
            try:
                passed, count, skips, seconds, output = job.result()
            except Exception as error:  # A crashed kernel ends its process and breaks the pool.
                passed, count, skips, seconds, output = False, 0, 0, 0, f"{type(error).__name__}: {error}\n"
            print(f"{output}{jobs[job]}: {seconds:.1f} s\n", flush=True)
            tests, skipped = tests + count, skipped + skips
            if not passed:
                failed.append(jobs[job])
    print(f"Ran {tests} tests from {len(names)} files, {skipped} skipped")
    if failed or not names:
        sys.exit(f"FAILED: {', '.join(sorted(failed)) or 'no test files'}")


if __name__ == "__main__":
    main()
