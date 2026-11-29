#include <stdio.h>
#include <unistd.h>

#include "my_application.h"

int main(int argc, char** argv) {
  int status;
  {
    g_autoptr(MyApplication) app = my_application_new();
    status = g_application_run(G_APPLICATION(app), argc, argv);
  }
  // Leave without running exit handlers. The NVIDIA driver's handler tears down
  // EGL while Flutter's render threads may still be drawing, which crashed the app
  // on every close (SIGSEGV in libnvidia-eglcore). Nothing else needs them: the
  // Dart side stops syncing before the window closes, and SQLite only ever
  // commits whole transactions.
  fflush(nullptr);  // keep the last log lines
  _exit(status);
}
