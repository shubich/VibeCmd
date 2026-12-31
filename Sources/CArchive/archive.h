#include <sys/types.h>
#include <stdint.h>

// macOS exports libarchive but does not ship its headers in the SDK.
struct archive;
struct archive_entry;
const char *archive_error_string(struct archive *);
struct archive *archive_read_new(void);
int archive_read_support_format_zip(struct archive *);
int archive_read_support_format_7zip(struct archive *);
int archive_read_support_format_rar(struct archive *);
int archive_read_support_format_rar5(struct archive *);
int archive_read_support_format_tar(struct archive *);
int archive_read_open_filename(struct archive *, const char *, size_t);
int archive_read_add_passphrase(struct archive *, const char *);
const char *archive_entry_hardlink(struct archive_entry *);
const char *archive_entry_symlink(struct archive_entry *);
int archive_read_extract(struct archive *, struct archive_entry *, int);
enum {
    ARCHIVE_EXTRACT_NO_OVERWRITE = 0x0008,
    ARCHIVE_EXTRACT_TIME = 0x0004,
    ARCHIVE_EXTRACT_SECURE_SYMLINKS = 0x0100,
    ARCHIVE_EXTRACT_SECURE_NODOTDOT = 0x0200
};
int archive_read_data_skip(struct archive *);
const char *archive_entry_pathname_utf8(struct archive_entry *);
mode_t archive_entry_filetype(struct archive_entry *);
int archive_entry_size_is_set(struct archive_entry *);
int archive_entry_is_encrypted(struct archive_entry *);
int64_t archive_entry_size(struct archive_entry *);
int archive_entry_mtime_is_set(struct archive_entry *);
time_t archive_entry_mtime(struct archive_entry *);
struct archive *archive_read_disk_new(void);
int archive_read_disk_set_symlink_physical(struct archive *);
int archive_read_disk_open(struct archive *, const char *);
int archive_read_disk_can_descend(struct archive *);
int archive_read_disk_descend(struct archive *);
int archive_read_next_header(struct archive *, struct archive_entry **);
ssize_t archive_read_data(struct archive *, void *, size_t);
int archive_read_free(struct archive *);
const char *archive_entry_pathname(struct archive_entry *);
void archive_entry_copy_pathname(struct archive_entry *, const char *);
struct archive *archive_write_new(void);
int archive_write_set_format_zip(struct archive *);
int archive_write_set_format_7zip(struct archive *);
int archive_write_set_format_pax_restricted(struct archive *);
int archive_write_set_options(struct archive *, const char *);
int archive_write_set_passphrase(struct archive *, const char *);
int archive_write_open_filename(struct archive *, const char *);
int archive_write_header(struct archive *, struct archive_entry *);
ssize_t archive_write_data(struct archive *, const void *, size_t);
int archive_write_finish_entry(struct archive *);
int archive_write_close(struct archive *);
int archive_write_free(struct archive *);
