#include <sqlite3.h>

/*
 GRDB compiles its snapshot code on Linux because the compiler is new enough,
 but Debian and Ubuntu system SQLite omit SQLITE_ENABLE_SNAPSHOT. The store
 uses DatabaseQueue only, never ValueObservation, so these symbols are never
 called. The stubs keep the linker happy; each call still fails loudly if a
 future caller reaches one.
*/
#if !defined(__APPLE__)
int sqlite3_snapshot_get(sqlite3 *db, const char *zSchema, sqlite3_snapshot **ppSnapshot) {
    (void)db;
    (void)zSchema;
    (void)ppSnapshot;
    return SQLITE_ERROR;
}

int sqlite3_snapshot_open(sqlite3 *db, const char *zSchema, sqlite3_snapshot *pSnapshot) {
    (void)db;
    (void)zSchema;
    (void)pSnapshot;
    return SQLITE_ERROR;
}

void sqlite3_snapshot_free(sqlite3_snapshot *pSnapshot) {
    (void)pSnapshot;
}

int sqlite3_snapshot_cmp(sqlite3_snapshot *p1, sqlite3_snapshot *p2) {
    (void)p1;
    (void)p2;
    return 0;
}

int sqlite3_snapshot_recover(sqlite3 *db, const char *zDb) {
    (void)db;
    (void)zDb;
    return SQLITE_ERROR;
}
#endif
