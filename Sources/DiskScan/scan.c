#include "DiskScan.h"

#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/attr.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/vnode.h>
#include <unistd.h>

#define MAX_THREADS 32
#define BUFFER_SIZE (256 * 1024)

typedef struct {
   uint32_t thread;
   uint32_t index;
} node_ref;

typedef struct job {
   struct job *next;
   node_ref node;
   char path[];
} job;

typedef struct {
   node_ref folder;
   uint32_t first;
   uint32_t count;
   bool unread;
} span;

typedef struct {
   uint32_t index;
   uint64_t file;
} linked_file;

typedef struct {
   struct scanner *scanner;
   uint32_t number;
   disk_node *nodes;
   uint32_t count, capacity;
   char *names;
   uint32_t names_size, names_capacity;
   span *spans;
   uint32_t span_count, span_capacity;
   linked_file *links;
   uint32_t link_count, link_capacity;
   char *buffer;
   bool full;
} worker;

typedef struct scanner {
   pthread_mutex_t lock;
   pthread_cond_t changed;
   job *waiting;
   int active;
   dev_t device;
   disk_progress *progress;
   worker workers[MAX_THREADS];
} scanner;

static bool reserve(void **items, uint32_t *capacity, uint32_t needed, size_t size) {
   if (needed <= *capacity) return true;

   uint32_t grown = *capacity ? *capacity : 1024;
   while (grown < needed) grown = grown > UINT32_MAX / 2 ? UINT32_MAX : grown * 2;

   void *moved = realloc(*items, (size_t)grown * size);
   if (!moved) return false;

   *items = moved;
   *capacity = grown;
   return true;
}

static job *make_job(const char *parent, const char *name, node_ref node) {
   size_t parent_length = strlen(parent), name_length = strlen(name);
   bool needs_slash = name_length > 0 && (parent_length == 0 || parent[parent_length - 1] != '/');
   job *made = malloc(sizeof(job) + parent_length + name_length + 2);
   if (!made) return NULL;

   made->next = NULL;
   made->node = node;
   memcpy(made->path, parent, parent_length);
   if (needs_slash) made->path[parent_length++] = '/';
   memcpy(made->path + parent_length, name, name_length + 1);
   return made;
}

static bool add_node(worker *self, const char *name, const disk_node *facts, uint64_t file, uint32_t links) {
   uint32_t length = (uint32_t)strlen(name) + 1;
   bool has_room = self->count < UINT32_MAX - 1 && self->names_size < UINT32_MAX - length
      && reserve((void **)&self->nodes, &self->capacity, self->count + 1, sizeof(disk_node))
      && reserve((void **)&self->names, &self->names_capacity, self->names_size + length, 1);
   if (!has_room) return false;

   disk_node *node = &self->nodes[self->count];
   *node = *facts;
   node->name = self->names_size;
   memcpy(self->names + self->names_size, name, length);
   self->names_size += length;

   bool is_shared_file = links > 1 && facts->kind == DISK_FILE;
   if (is_shared_file) {
      if (!reserve((void **)&self->links, &self->link_capacity, self->link_count + 1, sizeof(linked_file))) return false;
      self->links[self->link_count++] = (linked_file){self->count, file};
   }

   self->count++;
   return true;
}

#define TAKE(target) do { memcpy(&(target), field, sizeof(target)); field += sizeof(target); } while (0)

static void read_folder(worker *self, job *work) {
   scanner *shared = self->scanner;
   struct attrlist wanted = {.bitmapcount = ATTR_BIT_MAP_COUNT};
   wanted.commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_ERROR | ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE
      | ATTR_CMN_MODTIME | ATTR_CMN_FLAGS | ATTR_CMN_FILEID;
   wanted.dirattr = ATTR_DIR_MOUNTSTATUS;
   wanted.fileattr = ATTR_FILE_LINKCOUNT | ATTR_FILE_TOTALSIZE | ATTR_FILE_ALLOCSIZE;

   uint32_t first = self->count;
   int64_t allocated_here = 0;
   job *found = NULL, *last_found = NULL;
   int folder = open(work->path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
   bool unread = folder < 0;
   int count = 0;

   while (!unread && !shared->progress->cancelled
          && (count = getattrlistbulk(folder, &wanted, self->buffer, BUFFER_SIZE, 0)) > 0) {
      char *entry = self->buffer;

      for (int index = 0; index < count; index++) {
         uint32_t length = 0, links = 1, status = 0, flags = 0, error = 0;
         attribute_set_t given;
         dev_t device = shared->device;
         fsobj_type_t type = 0;
         struct timespec modified = {0};
         uint64_t file = 0;
         off_t logical = 0, allocated = 0;
         const char *name = "";

         memcpy(&length, entry, sizeof length);
         memcpy(&given, entry + sizeof length, sizeof given);
         char *field = entry + sizeof length + sizeof given;

         if (given.commonattr & ATTR_CMN_ERROR) TAKE(error);
         if (given.commonattr & ATTR_CMN_NAME) {
            attrreference_t reference;
            memcpy(&reference, field, sizeof reference);
            name = field + reference.attr_dataoffset;
            field += sizeof reference;
         }
         if (given.commonattr & ATTR_CMN_DEVID) TAKE(device);
         if (given.commonattr & ATTR_CMN_OBJTYPE) TAKE(type);
         if (given.commonattr & ATTR_CMN_MODTIME) TAKE(modified);
         if (given.commonattr & ATTR_CMN_FLAGS) TAKE(flags);
         if (given.commonattr & ATTR_CMN_FILEID) TAKE(file);
         if (given.dirattr & ATTR_DIR_MOUNTSTATUS) TAKE(status);
         if (given.fileattr & ATTR_FILE_LINKCOUNT) TAKE(links);
         if (given.fileattr & ATTR_FILE_TOTALSIZE) TAKE(logical);
         if (given.fileattr & ATTR_FILE_ALLOCSIZE) TAKE(allocated);
         entry += length;

         disk_node facts = {0};
         facts.kind = type == VDIR ? DISK_FOLDER : type == VREG ? DISK_FILE : type == VLNK ? DISK_LINK : DISK_OTHER;
         facts.allocated = allocated;
         facts.logical = logical;
         facts.modified = modified.tv_sec > 0 ? (uint32_t)modified.tv_sec : 0;
         bool is_elsewhere = device != shared->device || (status & DIR_MNTSTATUS_MNTPOINT);
         if (flags & SF_DATALESS) facts.flags |= DISK_CLOUD_ONLY;
         if (is_elsewhere) facts.flags |= DISK_OTHER_VOLUME;
         if (error) facts.flags |= DISK_UNREAD;

         if (!add_node(self, name, &facts, file, links)) {
            self->full = true;
            unread = true;
            break;
         }

         allocated_here += allocated;
         bool should_descend = facts.kind == DISK_FOLDER && facts.flags == 0;
         if (!should_descend) continue;

         job *next = make_job(work->path, name, (node_ref){self->number, self->count - 1});
         if (!next) {
            self->full = true;
            continue;
         }

         next->next = found;
         found = next;
         if (!last_found) last_found = next;
      }
   }

   if (count < 0) unread = true;
   if (folder >= 0) close(folder);

   if (reserve((void **)&self->spans, &self->span_capacity, self->span_count + 1, sizeof(span)))
      self->spans[self->span_count++] = (span){work->node, first, self->count - first, unread};
   else
      self->full = true;

   __atomic_fetch_add(&shared->progress->entries, self->count - first, __ATOMIC_RELAXED);
   __atomic_fetch_add(&shared->progress->allocated, allocated_here, __ATOMIC_RELAXED);

   if (found) {
      pthread_mutex_lock(&shared->lock);
      last_found->next = shared->waiting;
      shared->waiting = found;
      pthread_cond_broadcast(&shared->changed);
      pthread_mutex_unlock(&shared->lock);
   }
}

static void *run_worker(void *argument) {
   worker *self = argument;
   scanner *shared = self->scanner;
   setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF);
   pthread_mutex_lock(&shared->lock);

   for (;;) {
      while (!shared->waiting && shared->active) pthread_cond_wait(&shared->changed, &shared->lock);
      if (!shared->waiting) break;

      job *work = shared->waiting;
      shared->waiting = work->next;
      shared->active++;
      pthread_mutex_unlock(&shared->lock);

      if (!shared->progress->cancelled) read_folder(self, work);
      free(work);

      pthread_mutex_lock(&shared->lock);
      shared->active--;
      if (!shared->active && !shared->waiting) pthread_cond_broadcast(&shared->changed);
   }

   pthread_mutex_unlock(&shared->lock);
   return NULL;
}

static int by_file(const void *left, const void *right) {
   const linked_file *a = left, *b = right;
   if (a->file != b->file) return a->file < b->file ? -1 : 1;
   return a->index < b->index ? -1 : a->index > b->index;
}

/* Turns the per-thread pieces into one breadth-first array and adds sizes up to the root. */
static bool assemble(scanner *shared, int threads, disk_tree *tree) {
   uint64_t total = 1, names_total = 0, links_total = 0;
   uint64_t node_base[MAX_THREADS], name_base[MAX_THREADS];

   for (int index = 0; index < threads; index++) {
      node_base[index] = total;
      name_base[index] = names_total;
      total += shared->workers[index].count;
      names_total += shared->workers[index].names_size;
      links_total += shared->workers[index].link_count;
   }

   if (total >= UINT32_MAX || names_total >= UINT32_MAX) return false;

   disk_node *ordered = calloc(total, sizeof(disk_node));
   uint32_t *raw_of = malloc(total * sizeof(uint32_t));
   uint32_t *raw_first = calloc(total, sizeof(uint32_t));
   uint32_t *raw_count = calloc(total, sizeof(uint32_t));
   uint32_t *place_of = calloc(total, sizeof(uint32_t));
   linked_file *links = malloc((links_total + 1) * sizeof(linked_file));
   char *names = malloc(names_total + 1);
   bool has_memory = ordered && raw_of && raw_first && raw_count && place_of && links && names;

   if (!has_memory) {
      free(ordered); free(raw_of); free(raw_first); free(raw_count); free(place_of); free(links); free(names);
      return false;
   }

   uint8_t root_flags = 0;
   for (int index = 0; index < threads; index++) {
      worker *one = &shared->workers[index];
      if (one->names_size) memcpy(names + name_base[index], one->names, one->names_size);

      for (uint32_t number = 0; number < one->span_count; number++) {
         span *piece = &one->spans[number];
         bool is_root = piece->folder.thread == UINT32_MAX;
         uint64_t raw = is_root ? 0 : node_base[piece->folder.thread] + piece->folder.index;
         raw_first[raw] = (uint32_t)(node_base[index] + piece->first);
         raw_count[raw] = piece->count;
         if (!piece->unread) continue;

         tree->unread++;
         if (is_root) root_flags |= DISK_UNREAD;
         else shared->workers[piece->folder.thread].nodes[piece->folder.index].flags |= DISK_UNREAD;
      }
   }

   ordered[0].kind = DISK_FOLDER;
   ordered[0].flags = root_flags;
   raw_of[0] = 0;
   uint32_t filled = 1;

   for (uint32_t place = 0; place < filled; place++) {
      uint32_t raw = raw_of[place];
      ordered[place].first_child = filled;
      ordered[place].child_count = raw_count[raw];

      int owner = 0;
      while (owner + 1 < threads && raw_first[raw] >= node_base[owner + 1]) owner++;

      for (uint32_t number = 0; number < raw_count[raw]; number++) {
         uint32_t child = raw_first[raw] + number;
         ordered[filled] = shared->workers[owner].nodes[child - node_base[owner]];
         ordered[filled].name += (uint32_t)name_base[owner];
         ordered[filled].parent = place;
         raw_of[filled] = child;
         place_of[child] = filled;
         filled++;
      }
   }

   uint64_t link_number = 0;
   for (int index = 0; index < threads; index++) {
      worker *one = &shared->workers[index];
      for (uint32_t number = 0; number < one->link_count; number++) {
         uint32_t place = place_of[node_base[index] + one->links[number].index];
         links[link_number++] = (linked_file){place, one->links[number].file};
      }
   }

   qsort(links, link_number, sizeof(linked_file), by_file);
   for (uint64_t number = 1; number < link_number; number++) {
      if (links[number].file != links[number - 1].file) continue;
      ordered[links[number].index].allocated = 0;
      ordered[links[number].index].logical = 0;
      ordered[links[number].index].flags |= DISK_REPEATED_LINK;
   }

   for (uint32_t place = filled - 1; place > 0; place--) {
      disk_node *node = &ordered[place], *parent = &ordered[node->parent];
      if (node->kind != DISK_FOLDER) node->files = 1;
      parent->allocated += node->allocated;
      parent->logical += node->logical;
      parent->files += node->files;
      if (node->kind != DISK_FOLDER) node->files = 0;
   }

   free(raw_of); free(raw_first); free(raw_count); free(place_of); free(links);
   tree->nodes = ordered;
   tree->count = filled;
   tree->names = names;
   tree->names_size = (uint32_t)names_total;
   return true;
}

disk_tree *disk_scan(const char *path, int threads, disk_progress *progress) {
   disk_progress unused = {0};
   struct stat facts;
   disk_tree *tree = calloc(1, sizeof(disk_tree));
   scanner *shared = calloc(1, sizeof(scanner));

   if (!tree || !shared) {
      free(tree); free(shared);
      return NULL;
   }

   if (stat(path, &facts) != 0) tree->error = errno;
   else if (!S_ISDIR(facts.st_mode)) tree->error = ENOTDIR;

   if (tree->error) {
      free(shared);
      return tree;
   }

   threads = threads < 1 ? 1 : threads > MAX_THREADS ? MAX_THREADS : threads;
   shared->progress = progress ? progress : &unused;
   shared->device = facts.st_dev;
   pthread_mutex_init(&shared->lock, NULL);
   pthread_cond_init(&shared->changed, NULL);
   shared->waiting = make_job(path, "", (node_ref){UINT32_MAX, 0});

   pthread_t pool[MAX_THREADS];
   int started = 0;
   pthread_attr_t attributes;
   pthread_attr_init(&attributes);
   pthread_attr_set_qos_class_np(&attributes, QOS_CLASS_USER_INITIATED, 0);

   for (int index = 0; index < threads; index++) {
      worker *one = &shared->workers[index];
      one->scanner = shared;
      one->number = (uint32_t)index;
      one->buffer = malloc(BUFFER_SIZE);
      if (!one->buffer || pthread_create(&pool[index], &attributes, run_worker, one) != 0) break;
      started++;
   }

   for (int index = 0; index < started; index++) pthread_join(pool[index], NULL);
   pthread_attr_destroy(&attributes);

   bool ran_out = started == 0;
   for (int index = 0; index < threads; index++) ran_out = ran_out || shared->workers[index].full;

   if (shared->progress->cancelled) tree->error = ECANCELED;
   else if (ran_out || !assemble(shared, threads, tree)) tree->error = ENOMEM;

   while (shared->waiting) {
      job *left = shared->waiting;
      shared->waiting = left->next;
      free(left);
   }

   for (int index = 0; index < threads; index++) {
      worker *one = &shared->workers[index];
      free(one->nodes); free(one->names); free(one->spans); free(one->links); free(one->buffer);
   }

   pthread_mutex_destroy(&shared->lock);
   pthread_cond_destroy(&shared->changed);
   free(shared);
   return tree;
}

void disk_free(disk_tree *tree) {
   if (!tree) return;
   free(tree->nodes);
   free(tree->names);
   free(tree);
}
