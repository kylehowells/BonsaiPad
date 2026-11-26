#pragma once

// Calls are serialized by LinuxShell. The returned output is caller-owned.
int BP_LinuxBoot(const char *root, const char *workspace);
int BP_LinuxImport(const char *archive, const char *root);
const char *BP_LinuxImportError(void);
char *BP_LinuxRun(const char *command, int timeoutSeconds);
void BP_LinuxCancel(void);
void BP_LinuxFree(char *output);
