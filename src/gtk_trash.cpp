#include "gtk.hpp"
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

namespace desktop {
bool TrashReceipt::matches() const {
    struct stat st{};
    if (lstat(path.c_str(), &st) || st.st_dev != device || st.st_ino != inode) return false;
    auto *metadata = g_key_file_new();
    g_key_file_load_from_file(metadata, info.c_str(), G_KEY_FILE_NONE, nullptr);
    auto *encoded = g_key_file_get_value(metadata, "Trash Info", "Path", nullptr);
    auto *decoded = encoded ? g_uri_unescape_string(encoded, nullptr) : nullptr;
    bool ok = decoded && original == decoded;
    g_free(decoded);
    g_free(encoded);
    g_key_file_unref(metadata);
    return ok;
}

std::string TrashReceipt::restore() const {
    if (!matches()) return "The item in Trash changed or moved.";
    auto slash = original.rfind('/');
    int dest = open(original.substr(0, slash ? slash : 1).c_str(), O_PATH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (dest < 0) return g_strerror(errno);
    struct stat st{};
    std::string error;
    if (fstat(dest, &st) || st.st_dev != device || st.st_ino != parent)
        error = "The original folder changed or moved.";
    else if (renameat2(AT_FDCWD, path.c_str(), dest, original.c_str() + slash + 1, RENAME_NOREPLACE))
        error = errno == EEXIST ? "The original name is already in use." : g_strerror(errno);
    else
        unlink(info.c_str());
    close(dest);
    return error;
}

void Window::confirmTrash() {
    if (!selected || scanJob || trashJob || confirmation || preferences) return;
    const auto name = displayPath(selectedOwner->name(*selected));
    auto *dialog = gtk_message_dialog_new(
        window, static_cast<GtkDialogFlags>(GTK_DIALOG_MODAL | GTK_DIALOG_DESTROY_WITH_PARENT),
        GTK_MESSAGE_QUESTION, GTK_BUTTONS_NONE, "Move “%s” to Trash?", name.c_str());
    const auto location = displayPath(pathOf(*data, *selectedOwner, selected).c_str());
    const auto details = location + "\n" + displaySize(selected->bytes) +
                         (selected->folder ? " · Includes enclosed items" : "") +
                         (containsLinks(*selected) ? "\nSome files share space with other hard links." : "");
    gtk_message_dialog_format_secondary_text(GTK_MESSAGE_DIALOG(dialog), "%s", details.c_str());
    gtk_dialog_add_button(GTK_DIALOG(dialog), "Cancel", GTK_RESPONSE_CANCEL);
    auto *trash = gtk_dialog_add_button(GTK_DIALOG(dialog), "Move to Trash", GTK_RESPONSE_ACCEPT);
    gtk_widget_add_css_class(trash, "destructive-action");
    gtk_dialog_set_default_response(GTK_DIALOG(dialog), GTK_RESPONSE_CANCEL);
    confirmation = GTK_WINDOW(dialog);
    updateActions();
    g_signal_connect(dialog, "response", G_CALLBACK(+[](GtkDialog *dialog, int response, gpointer p) {
                         auto &self = *static_cast<Window *>(p);
                         self.confirmation = nullptr;
                         gtk_window_destroy(GTK_WINDOW(dialog));
                         if (response == GTK_RESPONSE_ACCEPT)
                             self.beginTrash();
                         else {
                             self.log("trash-canceled", "");
                             self.updateActions();
                         }
                     }),
                     this);
    gtk_window_present(confirmation);
}

void Window::beginTrash(bool restoring) {
    if (!data || trashJob || confirmation || scanJob || (restoring ? !undo : !selected)) return;
    struct Completion {
        GApplication *app;
        GWeakRef window;
    };
    auto job = std::make_shared<TrashJob>();
    job->restoring = restoring;
    if (restoring)
        job->receipt = undo;
    else {
        job->path = pathOf(*data, *selectedOwner, selected);
        job->owner = selectedOwner;
        job->entry = selected;
    }
    trashJob = job;
    setStatus(restoring ? "Restoring item…" : "Moving item to Trash…");
    updateActions();
    log(restoring ? "restore-started" : "trash-started", "");
    auto *completion = new Completion{G_APPLICATION(gtk_window_get_application(window)), {}};
    g_weak_ref_init(&completion->window, G_OBJECT(window));
    g_application_hold(completion->app);
    try {
        std::thread([job, completion, data = data, logging = logEnabled] {
            try {
                if (job->restoring)
                    job->error = job->receipt->restore();
                else {
                    auto *file = g_file_new_for_path(job->path.c_str());
                    GError *error = nullptr;
                    if (!stillMatches(*data, *job->owner, *job->entry)) {
                        job->error = "This item changed since the scan. Rescan the folder to update it.";
                    } else if (!g_file_trash(file, nullptr, &error)) {
                        job->error = error ? error->message : "Trash is unavailable for this item.";
                    } else {
                        auto name = std::string(job->owner->name(*job->entry));
                        auto base = std::string(g_get_user_data_dir()) + "/Trash/";
                        TrashReceipt receipt{
                            base + "files/" + name, job->path,         base + "info/" + name + ".trashinfo",
                            data->device,           job->owner->inode, job->entry->inode};
                        if (receipt.matches()) job->receipt = std::move(receipt);
                    }
                    g_object_unref(file);
                    g_clear_error(&error);
                }
            } catch (const std::exception &e) {
                job->error = e.what();
            }
            logEvent(*logging, job->restoring ? "restore" : "trash", job->error.empty() ? "completed" : "failed");
            job->done.store(true, std::memory_order_release);
            g_idle_add(
                +[](gpointer p) -> gboolean {
                    std::unique_ptr<Completion> completion(static_cast<Completion *>(p));
                    auto *window = g_weak_ref_get(&completion->window);
                    g_weak_ref_clear(&completion->window);
                    if (window) {
                        auto *self = static_cast<Window *>(g_object_get_data(G_OBJECT(window), "spiral-state"));
                        if (self) self->poll();
                        g_object_unref(window);
                    }
                    g_application_release(completion->app);
                    return G_SOURCE_REMOVE;
                },
                completion);
        }).detach();
    } catch (const std::exception &e) {
        g_application_release(completion->app);
        g_weak_ref_clear(&completion->window);
        delete completion;
        job->error = e.what();
        log("trash-error", "");
        job->done.store(true, std::memory_order_release);
        poll();
    }
}

}
