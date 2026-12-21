# longest continuous subarray with sum equals k
def main():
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


if __name__ == "__main__":
    main()
