#include <stdio.h>
#include <stdint.h>
#include "utils.h"
#include <string.h>
#include <stdlib.h>
#include <cuda_runtime.h>

// CUDA sprintf alternative for nonce finding. Converts integer to its string representation. Returns string's length.
__device__ int intToString(uint64_t num, char* out) {
    if (num == 0) {
        out[0] = '0';
        out[1] = '\0';
        return 2;
    }

    int i = 0;
    while (num != 0) {
        int digit = num % 10;
        num /= 10;
        out[i++] = '0' + digit;
    }

    // Reverse the string
    for (int j = 0; j < i / 2; j++) {
        char temp = out[j];
        out[j] = out[i - j - 1];
        out[i - j - 1] = temp;
    }
    out[i] = '\0';
    return i;
}

// CUDA strlen implementation.
__host__ __device__ size_t d_strlen(const char *str) {
    size_t len = 0;
    while (str[len] != '\0') {
        len++;
    }
    return len;
}

// CUDA strcpy implementation.
__device__ void d_strcpy(char *dest, const char *src){
    int i = 0;
    while ((dest[i] = src[i]) != '\0') {
        i++;
    }
}

// CUDA strcat implementation.
__device__ void d_strcat(char *dest, const char *src){
    while (*dest != '\0') {
        dest++;
    }
    while (*src != '\0') {
        *dest = *src;
        dest++;
        src++;
    }
    *dest = '\0';
}

// Compute SHA256 and convert to hex
__host__ __device__ void apply_sha256(const BYTE *input, BYTE *output) {
    size_t input_length = d_strlen((const char *)input);
    SHA256_CTX ctx;
    BYTE buf[SHA256_BLOCK_SIZE];
    const char hex_chars[] = "0123456789abcdef";

    sha256_init(&ctx);
    sha256_update(&ctx, input, input_length);
    sha256_final(&ctx, buf);

    for (size_t i = 0; i < SHA256_BLOCK_SIZE; i++) {
        output[i * 2]     = hex_chars[(buf[i] >> 4) & 0x0F];  // High nibble
        output[i * 2 + 1] = hex_chars[buf[i] & 0x0F];         // Low nibble
    }
    output[SHA256_BLOCK_SIZE * 2] = '\0'; // Null-terminate
}

// Compare two hashes
__host__ __device__ int compare_hashes(BYTE* hash1, BYTE* hash2) {
    for (int i = 0; i < SHA256_HASH_SIZE; i++) {
        if (hash1[i] < hash2[i]) {
            return -1; // hash1 is lower
        } else if (hash1[i] > hash2[i]) {
            return 1; // hash2 is lower
        }
    }
    return 0; // hashes are equal
}

__global__ void compute_hashes(BYTE *transactions, BYTE *hashes, int transaction_size, int n) {
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i < n) {
        apply_sha256(transactions + i * transaction_size, hashes + i * SHA256_HASH_SIZE);
    }
}

__global__ void compute_combined_hashes(BYTE *hashes, int add_exp, int n) {
    long long i = (blockIdx.x * blockDim.x + threadIdx.x) << (add_exp + 1);
    if (i < n) {
        BYTE combined[SHA256_HASH_SIZE << 1];
        if (i + (1 << add_exp) < n) {
            d_strcpy((char *)combined, (const char *)hashes + i * SHA256_HASH_SIZE);
            d_strcat((char *)combined, (const char *)hashes + (i + (1 << add_exp)) * SHA256_HASH_SIZE);
        } else {
            d_strcpy((char *)combined, (const char *)hashes + i * SHA256_HASH_SIZE);
            d_strcat((char *)combined, (const char *)hashes + i * SHA256_HASH_SIZE);
        }
        apply_sha256(combined, hashes + i * SHA256_HASH_SIZE);
    }
}

__global__ void compute_nonce(BYTE *block_content, size_t current_length, BYTE *difficulty, uint32_t *valid_nonce, uint32_t max_nonce, uint32_t base) {
    uint32_t nonce = base + blockIdx.x * blockDim.x + threadIdx.x;
    if (nonce <= max_nonce) {
        BYTE block_hash[SHA256_HASH_SIZE];
        BYTE block_content_aux[BLOCK_SIZE];
        d_strcpy((char *)block_content_aux, (const char *)block_content);
        char nonce_string[NONCE_SIZE];
        intToString(nonce, nonce_string);
        d_strcpy((char *)block_content_aux + current_length, nonce_string);
        apply_sha256(block_content_aux, block_hash);
        if (compare_hashes(block_hash, difficulty) <= 0)
            atomicMin(valid_nonce, nonce);
    }
}

// TODO 1: Implement this function in CUDA
void construct_merkle_root(int transaction_size, BYTE *transactions, int max_transactions_in_a_block, int n, BYTE merkle_root[SHA256_HASH_SIZE]) {
    BYTE (*hashes)[SHA256_HASH_SIZE] = (BYTE (*)[SHA256_HASH_SIZE])malloc(max_transactions_in_a_block * SHA256_HASH_SIZE);
    if (!hashes) {
        fprintf(stderr, "Error: Unable to allocate memory for hashes\n");
        exit(EXIT_FAILURE);
    }

    cudaDeviceProp props;
	cudaGetDeviceProperties(&props, 0);
    BYTE *d_transactions;
    BYTE *d_hashes;
    cudaMalloc((void **) &d_transactions, max_transactions_in_a_block * transaction_size);
    cudaMalloc((void **) &d_hashes, max_transactions_in_a_block * SHA256_HASH_SIZE);
    cudaMemcpy(d_transactions, transactions, max_transactions_in_a_block * transaction_size, cudaMemcpyHostToDevice);
    compute_hashes<<<props.multiProcessorCount, 625>>>(d_transactions, d_hashes, transaction_size, n);
    cudaDeviceSynchronize();

    // Build the Merkle tree
    int add_exp = 0;
    for (int i = n; i > 1; i = (i + 1) >> 1) {
        compute_combined_hashes<<<props.multiProcessorCount, 625>>>(d_hashes, add_exp, n);
        cudaDeviceSynchronize();
        ++add_exp;
    }

    cudaMemcpy(hashes, d_hashes, SHA256_HASH_SIZE, cudaMemcpyDeviceToHost);

    memcpy(merkle_root, hashes[0], SHA256_HASH_SIZE);

    cudaFree(d_transactions);
    cudaFree(d_hashes);
    free(hashes);
}

// TODO 2: Implement this function in CUDA
int find_nonce(BYTE *difficulty, uint32_t max_nonce, BYTE *block_content, size_t current_length, BYTE *block_hash, uint32_t *valid_nonce) {
    BYTE *d_block_content;
    BYTE *d_difficulty;
    uint32_t *d_valid_nonce;
    cudaMalloc(&d_block_content, BLOCK_SIZE);
    cudaMalloc(&d_difficulty,  SHA256_HASH_SIZE);
    cudaMalloc(&d_valid_nonce,  sizeof(uint32_t));

    uint32_t val_max = (1ULL << 31) - 1;
    cudaMemcpy(d_valid_nonce, &val_max, sizeof(uint32_t), cudaMemcpyHostToDevice);
    cudaMemcpy(d_difficulty, difficulty, SHA256_HASH_SIZE * sizeof(BYTE), cudaMemcpyHostToDevice);
    cudaMemcpy(d_block_content, block_content, BLOCK_SIZE * sizeof(BYTE), cudaMemcpyHostToDevice);

    cudaDeviceProp props;
	cudaGetDeviceProperties(&props, 0);
    uint32_t base = 0;
    for (uint32_t i = 0; i < max_nonce / (props.multiProcessorCount * 630); ++i) {
        compute_nonce<<<props.multiProcessorCount, 630>>>(d_block_content, current_length, d_difficulty, d_valid_nonce, max_nonce, base);
        cudaDeviceSynchronize();
        cudaMemcpy(valid_nonce, d_valid_nonce, sizeof(uint32_t), cudaMemcpyDeviceToHost);
        if (*valid_nonce != (1ULL << 31) - 1) {
            char nonce_str[NONCE_SIZE];
            sprintf(nonce_str, "%u", *valid_nonce);
            strcpy((char*)block_content + current_length, nonce_str);
            apply_sha256(block_content, block_hash);
            cudaFree(d_block_content);
            cudaFree(d_difficulty);
            cudaFree(d_valid_nonce);
            return 0;
        }
        base += props.multiProcessorCount * 630 - 1;
    }
    return 1;
}

__global__ void dummy_kernel() {}

// Warm-up function
void warm_up_gpu() {
    BYTE *dummy_data;
    cudaMalloc((void **)&dummy_data, 256);
    dummy_kernel<<<1, 1>>>();
    cudaDeviceSynchronize();
    cudaFree(dummy_data);
}
