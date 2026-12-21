# longest continuous subarray with sum equals k
_, k = map(int, input().split())
arr = [int(x) for x in input().split()]

for i in range(1, len(arr)):
  arr[i] += arr[i - 1]

best_pos = -1
best_len = 0

for j in range(len(arr)):
  for i in range(j - best_len - 1, -1, -1):
    if arr[j] - (0 if i == 0 else arr[i - 1]) == k:
      best_pos = i
      best_len = j - i + 1

print(best_pos, best_len)
