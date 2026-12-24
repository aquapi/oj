# longest continuous subarray with sum equals k
_, k = map(int, input().split())
arr = [int(x) for x in input().split()]
arr_len = len(arr)

for i in range(1, len(arr)):
  arr[i] += arr[i - 1]

best_pos = -1
best_len = 0

for j in range(best_len, arr_len):
  if arr[j] == k:
    best_pos = 0
    best_len = j + 1;

for i in range(1, arr_len):
  for j in range(i + best_len, arr_len):
    if arr[j] - arr[i - 1] == k:
      best_pos = i
      best_len = j - i + 1

print(best_pos, best_len)
