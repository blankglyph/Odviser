#include "../api.h"

static int step(int x) { return x + 1; }

int api_run(int x) {
    odin_report(x);
    return step(x);
}
