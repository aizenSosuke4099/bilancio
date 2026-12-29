// Orologio finto per le fotografie (GIORNO): sposta l'ora vista dall'app senza toccarne il codice. È lo stesso della vita simulata.
#include <sys/time.h>
#include <time.h>
static double scarto = 0;   // secondi da aggiungere all'ora vera
__attribute__((visibility("default"))) void orologio_scarto(double s) { scarto = s; }
static int mia_clock_gettime(clockid_t c, struct timespec *t) {
    int r = clock_gettime(c, t);
    if (r == 0 && c == CLOCK_REALTIME) { double s = scarto; t->tv_sec += (time_t)s; }
    return r;
}
static int mia_gettimeofday(struct timeval *t, void *z) {
    int r = gettimeofday(t, z);
    if (r == 0 && t) t->tv_sec += (time_t)scarto;
    return r;
}
static time_t mia_time(time_t *p) { time_t t = time(0) + (time_t)scarto; if (p) *p = t; return t; }
#define SOSTITUISCI(nuova, vecchia) __attribute__((used)) static struct { const void *a, *b; } s_##vecchia __attribute__((section("__DATA,__interpose"))) = { (const void *)&nuova, (const void *)&vecchia };
SOSTITUISCI(mia_clock_gettime, clock_gettime)
SOSTITUISCI(mia_gettimeofday, gettimeofday)
SOSTITUISCI(mia_time, time)
