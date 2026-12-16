#include "../api.h"

static int step(int x) { return x + 2; }

int other(int x, int (*callback)(int)) {
    return api_run(step(x)) + callback(x);
}
