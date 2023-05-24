#ifndef MINUNIT_H
#define MINUNIT_H

/* Classic minunit (http://www.jera.com/techinfo/jtns/jtn002.html), public
 * domain -- just enough shared assertion/runner boilerplate to keep hclo's
 * per-feature C test files small and consistent, without pulling in a real
 * test framework (fork-per-test isolation, mocking, a library to link --
 * more than a CFFI shim's smoke tests need). */

extern int mu_tests_run;

#define mu_assert(message, test) \
    do {                         \
        if (!(test))             \
            return message;      \
    } while (0)

#define mu_run_test(test)               \
    do {                                 \
        const char *message = test();   \
        mu_tests_run++;                 \
        if (message)                    \
            return message;             \
    } while (0)

#endif
