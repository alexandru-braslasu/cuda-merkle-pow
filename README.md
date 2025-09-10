# Assignment 2 – CUDA

**Student:** Braslasu Alexandru – 331CB  

---

## TODO1

For this task, I parallelized the first `for` loop, where each thread was responsible for saving the transaction hashes corresponding to its ID. Then, I transformed the `while` loop into a `for` loop that combines the previously obtained hashes **log(N)** times, each iteration corresponding to a level of the tree.  

In this way:
- Initially, we combine positions in the order `0, 1, 2, …, N`  
- Then `0, 2, 4, …, M*2`  
- Then `0, 4, 8, 12, …, M*2^2`  
- And so on.  

Finally, the hash obtained from all repeated **SHA-256** applications on the hashes (the Merkle root) is located at position `0` in the hash list.  

The underlying structure is similar to a **binary indexed tree**, where we always store the result (the root) at position `0` for the subsequence `[0...N]`.  

I also set the maximum number of blocks through `props.multiProcessorCount`, and for the number of threads per block I used the maximum possible before hitting errors due to per-block memory limits — which ended up being **625**. Ideally, I would have used the maximum of **1024 threads** per block, but that required too much space per thread.  

Essentially, the solution is very similar to the initial code, with the difference being in how the hashes are combined.  
- In the original implementation, one set of combinations was done, the number of hashes was halved, and then the process continued.  
- In this version, I combined hashes in **powers of 2 to powers of 2**, with the final result always being stored at position `0` in the hash list.  

---

## TODO2

For this task, I fragmented the initial `while` loop into a `for` loop with `(num_blocks * 630)` fewer iterations, each thread checking if the nonce equal to its ID is valid.  

To exactly match the functionality of the original code, where the first valid nonce satisfying the inequality  

`` compare_hashes(block_hash, difficulty) <= 0 ``

was returned, I chose to always select the **minimal nonce** — the first one in the interval `[0...max_nonce]`.  

Additionally, if `max_nonce` is larger than `(num_blocks * 630)`, a new kernel call is made for nonce discovery, but only for unexplored regions. To achieve this, I stored a base value to start from in each iteration. Once a solution is found, the search is stopped, since any subsequent valid nonce would not be the minimal one.  

Another possible approach would have been to **launch a kernel from within another kernel**, thereby fragmenting the inner `for` loop in `find_nonce` and significantly increasing efficiency through **dynamic parallelism**. However, the main issue was that `cudaDeviceSynchronize()` cannot be called inside a kernel in newer CUDA versions.  

In terms of efficiency, the algorithm processes chunks of `(props.multiProcessorCount * num_threads)` nonces at once, checking in parallel if any of them is valid.  

To fully preserve the original code’s structure and output, I used **`atomicMin()`** to always extract the smallest valid nonce — i.e., the first one in the interval `[0...max_nonce]`.  
