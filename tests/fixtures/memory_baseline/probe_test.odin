package baseline

// Included in the smoke index only when --include-tests is set.
test_file_allocation :: proc() {
    p := new(int)
    free(p)
}
