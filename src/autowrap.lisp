;;; SPDX-FileCopyrightText: © 2023 m-creations GmbH
;;; SPDX-License-Identifier: AGPL-3.0-or-later

(cl:in-package :hclo-ffi)

(autowrap:c-include
 (asdf:system-relative-pathname :hclo "libhclo/src/hclo.h")
 :spec-path (asdf:system-relative-pathname :hclo "src/spec/")
 :accessor-package :hclo-ffi.accessors
 :function-package :hclo-ffi.functions
 :release-p cl:t)
