#ifndef DISK_SCAN_H
#define DISK_SCAN_H

#include <stdbool.h>
#include <stdint.h>

enum {
   DISK_FILE = 0,
   DISK_FOLDER = 1,
   DISK_LINK = 2,
   DISK_OTHER = 3,
};

enum {
   DISK_UNREAD = 1 << 0,
   DISK_CLOUD_ONLY = 1 << 1,
   DISK_REPEATED_LINK = 1 << 2,
   DISK_OTHER_VOLUME = 1 << 3,
};

/* Nodes are in breadth-first order, so a parent always comes before its children
   and the children of one folder are next to each other. */
typedef struct {
   uint32_t parent;
   uint32_t first_child;
   uint32_t child_count;
   uint32_t name;
   int64_t allocated;
   int64_t logical;
   uint32_t files;
   uint32_t modified;
   uint8_t kind;
   uint8_t flags;
} disk_node;

typedef struct {
   disk_node *nodes;
   uint32_t count;
   char *names;
   uint32_t names_size;
   uint32_t unread;
   int error;
} disk_tree;

typedef struct {
   volatile int64_t entries;
   volatile int64_t allocated;
   volatile int32_t cancelled;
} disk_progress;

disk_tree *disk_scan(const char *path, int threads, disk_progress *progress);
void disk_free(disk_tree *tree);

#endif
