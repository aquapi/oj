import io
import os
import random
import sys

from main import main


# print out input
def generate_input():
    def create_test(arr: list[int], k: int | None = None):
        n = len(arr)

        if k is None:
            ri = random.randrange(n)
            k = sum(arr[ri : random.randrange(ri + 1, n + 1)])

        print(f"{n} {k}")
        for i in arr:
            print(i, end=" ")

    # 30 easy tests
    create_test([1, 2, 3, -2, 1, 4], 5)
    yield

    create_test([1, 2, 1, 5, 4], 0)
    yield

    create_test([5, 6, -2, -3, -7], 10)
    yield

    for _ in range(27):
        create_test(
            [
                # -1000 <= arr[i] <= 1000
                random.randrange(-1000, 1001)
                for _ in range(
                    # 50 <= n <= 1000
                    random.randrange(50, 1001)
                )
            ]
        )
        yield

    # 20 hard tests
    for _ in range(20):
        create_test(
            [
                # -100000 <= arr[i] <= 100000
                random.randrange(-100000, 100001)
                for _ in range(
                    # 10000 <= n <= 500000
                    random.randrange(10000, 500001)
                )
            ]
        )
        yield


if __name__ == "__main__":
    random.seed(42)
    TEST_DIR = '.tests'

    print(f'creating "{TEST_DIR}"')
    os.makedirs(TEST_DIR, exist_ok=True)

    # from this point only use stdout to output
    stdout = sys.stdout
    test_id = 1
    gen = generate_input()
    try:
        while True:
            sys.stdout = io.StringIO()
            next(gen)

            input_str = sys.stdout.getvalue()

            stdout.write(f"[test {test_id}] writing input file\n")
            with open(os.path.join(TEST_DIR, f"{test_id}.in"), "w+") as infile:
                infile.write(input_str)

            sys.stdin = io.StringIO(input_str)
            stdout.write(f"[test {test_id}] writing output file\n")
            with open(os.path.join(TEST_DIR, f"{test_id}.out"), "w+") as outfile:
                sys.stdout = outfile
                main()

            stdout.write(f"[test {test_id}] done\n")
            test_id += 1
    except StopIteration:
        pass
    finally:
        gen.close()
