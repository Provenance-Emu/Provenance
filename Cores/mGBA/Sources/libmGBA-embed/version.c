/* Provenance-owned replacement for mGBA's CMake-generated version.c
 * (mgba/src/core/version.c.in, values as mgba/version.cmake computes them for
 * a master checkout). Keep these in step with the mgba submodule commit when
 * it is bumped.
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at http://mozilla.org/MPL/2.0/. */
#include <mgba/core/version.h>

MGBA_EXPORT const char* const gitCommit = "c4fe856f2b33d116b8f54267359d4c81653759f6";
MGBA_EXPORT const char* const gitCommitShort = "c4fe856f";
MGBA_EXPORT const char* const gitBranch = "master";
MGBA_EXPORT const int gitRevision = 9204;
MGBA_EXPORT const char* const binaryName = "mgba";
MGBA_EXPORT const char* const projectName = "mGBA";
MGBA_EXPORT const char* const projectVersion = "0.11-9204-c4fe856f";
