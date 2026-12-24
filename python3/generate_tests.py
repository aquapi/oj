import io
import os
import random
import sys


# longest continuous subarray with sum equals k
def solve():
    _, k = map(int, input().split())
    arr = [int(x) for x in input().split()]

    # (sum(arr[0:i+1])) + k -> min i
    mp = {}

    best_pos = -1
    best_len = 0

    cur_sum = 0
    for j in range(len(arr)):
        # add prev sum
        target_sum = cur_sum + k
        if target_sum not in mp:
            mp[target_sum] = j

        cur_sum += arr[j]
        if cur_sum in mp:
            i = mp[cur_sum]
            new_len = j - i + 1
            if new_len > best_len:
                best_len = new_len
                best_pos = i

    print(best_pos, best_len)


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

    # 50 easy tests
    create_test([5, 1, 1, 1], 5)
    yield

    create_test([1, 2, 3, -2, 1, 4], 5)
    yield

    create_test([1, 2, 1, 5, 4], 0)
    yield

    create_test([5, 6, -2, -3, -7], 10)
    yield

    for _ in range(46):
        create_test(
            [
                random.randrange(-1000, 1001)
                for _ in range(
                    random.randrange(50, 1001)
                )
            ]
        )
        yield

    for _ in range(40):
        create_test(
            [
                random.randrange(-10000, 10001)
                for _ in range(
                    random.randrange(10000, 50000)
                )
            ]
        )
        yield

    for _ in range(10):
        create_test(
            [
                random.randrange(-100000, 100001)
                for _ in range(
                    random.randrange(100000, 500001)
                )
            ]
        )
        yield


if __name__ == "__main__":
    random.seed(42)
    TEST_DIR = ".tests"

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
                solve()

            stdout.write(f"[test {test_id}] done\n")
            test_id += 1
    except StopIteration:
        pass
    finally:
        gen.close()
