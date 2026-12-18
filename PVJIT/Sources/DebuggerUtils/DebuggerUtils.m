// Copyright 2020 Dolphin Emulator Project
// Licensed under GPLv2+
// Refer to the license.txt file included.

#import "DebuggerUtils.h"

#import <CoreFoundation/CoreFoundation.h>
#import <dlfcn.h>
#import <stdio.h>
#import <unistd.h>

#define CS_OPS_STATUS 0 /* OK */
#define CS_DEBUGGED 0x10000000 /* process is or has been debugged */
#define CS_RUNTIME 0x00010000 /* hardened runtime */
extern int csops(pid_t pid, unsigned int  ops, void * useraddr, size_t usersize);

#define PT_TRACEME 0
extern int ptrace(int a, int b, void* c, int d);

#define FLAG_PLATFORMIZE (1 << 1) /* jailbreakd - set as platform binary */

bool IsProcessDebugged()
{
  int flags;
  int retval = csops(getpid(), CS_OPS_STATUS, &flags, sizeof(flags));
  return retval == 0 && flags & CS_DEBUGGED;
}

bool IsProcessHardenedRuntime()
{
  return ProcessHardenedRuntimeState() == 1;
}

int ProcessHardenedRuntimeState()
{
  int flags = 0;
  if (csops(getpid(), CS_OPS_STATUS, &flags, sizeof(flags)) != 0)
  {
    return -1;
  }
  return (flags & CS_RUNTIME) != 0 ? 1 : 0;
}

int ProcessBooleanEntitlement(const char* key)
{
  // SecTask's header is macOS-only, but Mac Catalyst processes have the symbols, so look them up.
  typedef void* (*CreateFromSelfFn)(CFAllocatorRef);
  typedef CFTypeRef (*CopyValueFn)(void*, CFStringRef, CFErrorRef*);
  CreateFromSelfFn createFromSelf = (CreateFromSelfFn)dlsym(RTLD_DEFAULT, "SecTaskCreateFromSelf");
  CopyValueFn copyValue = (CopyValueFn)dlsym(RTLD_DEFAULT, "SecTaskCopyValueForEntitlement");
  if (key == NULL || createFromSelf == NULL || copyValue == NULL)
  {
    return -1;
  }

  void* task = createFromSelf(kCFAllocatorDefault);
  if (task == NULL)
  {
    return -1;
  }

  CFStringRef cfKey = CFStringCreateWithCString(kCFAllocatorDefault, key, kCFStringEncodingUTF8);
  if (cfKey == NULL)
  {
    CFRelease((CFTypeRef)task);
    return -1;
  }

  CFErrorRef error = NULL;
  CFTypeRef value = copyValue(task, cfKey, &error);
  CFRelease(cfKey);
  CFRelease((CFTypeRef)task);
  if (error != NULL)
  {
    // A failed read is not an absent entitlement: let the caller fall back.
    CFRelease(error);
    if (value != NULL)
    {
      CFRelease(value);
    }
    return -1;
  }
  if (value == NULL)
  {
    return 0;
  }

  int result = 0;
  if (CFGetTypeID(value) == CFBooleanGetTypeID())
  {
    result = CFBooleanGetValue((CFBooleanRef)value) ? 1 : 0;
  }
  else if (CFGetTypeID(value) == CFNumberGetTypeID())
  {
    int number = 0;
    result = (CFNumberGetValue((CFNumberRef)value, kCFNumberIntType, &number) && number != 0) ? 1 : 0;
  }
  CFRelease(value);
  return result;
}

bool SetProcessDebuggedWithPTrace()
{
  if (@available(iOS 14, *))
  {
    return false;
  }
  
  ptrace(PT_TRACEME, 0, NULL, 0);
  
  return true;
}

