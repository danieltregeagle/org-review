;;; org-review.el --- Schedule reviews for Org entries
;;
;; Copyright (C) 2025 Alan Schmitt
;;
;; Author: Alan Schmitt <alan.schmitt@polytechnique.org>
;; URL: https://github.com/brabalan/org-review
;; Version: 0.5
;; Keywords: calendar

;; This file is not part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation; either version 3, or (at your option)
;; any later version.
;;
;; This program is distributed in the hope that it will be useful, but
;; WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
;; General Public License for more details.
;;
;; You should have received a copy of the GNU General Public License
;; along with GNU Emacs. If not, see <http://www.gnu.org/licenses/>.
;;
;;; Commentary:
;;
;; This allows to schedule reviews of org entries.
;;
;; Entries will be scheduled for review if their NEXT_REVIEW or their
;; LAST_REVIEW property is set. The next review date is the
;; NEXT_REVIEW date, if it is present, otherwise it is computed from
;; the LAST_REVIEW property and the review delay, such as "+1m" (see
;; `org-review-entry-delay'). Note that the LAST_REVIEW property is
;; not considered as inherited, but REVIEW_DELAY is, allowing to set
;; it for whole subtrees.
;;
;; Checking of review dates is done through an agenda view, using the
;; `org-review-agenda-skip' skipping function. This function is based
;; on `org-review-toreview-p', that returns `nil' if no review is
;; necessary (no review planned or it happened recently), otherwise it
;; returns the date the review was first necessary (NEXT_REVIEW, or
;; LAST_REVIEW + REVIEW_DELAY, if it is in the past).
;;
;; To mark an entry as reviewed, use `org-review-mark-reviewed' (or
;; the older `org-review-insert-last-review'). It sets LAST_REVIEW to
;; the current date and, following `org-review-sets-next-date', the
;; next review date. With `org-review-prompt-next-date' it asks for
;; that date, with the computed one prefilled. With
;; `org-review-log-into-drawer' it records the review in the entry's
;; log, and with a prefix argument it asks for a note to add there.
;; `org-review-bulk-mark-reviewed' does the same without prompts, for
;; `org-agenda-bulk-custom-functions'.
;;
;; `org-review-state-mode' ties review dates to TODO states listed in
;; `org-review-state-delays': entering such a state sets NEXT_REVIEW
;; (asking for it when the change was interactive, after any state
;; note), and leaving it removes NEXT_REVIEW.
;;
;; Example use.
;;
;; 1 - To display the things to review in the agenda.
;;
;;   (setq org-agenda-custom-commands (quote ( ...
;;        ("R" "Review projects" tags-todo "-CANCELLED/"
;;         ((org-agenda-overriding-header "Reviews Scheduled")
;;         (org-agenda-skip-function 'org-review-agenda-skip)
;;         (org-agenda-cmp-user-defined 'org-review-compare)
;;         (org-agenda-sorting-strategy '(user-defined-down)))) ... )))
;;
;; 2 - To set key bindings to review from the agenda
;;
;;   (with-eval-after-load 'org-agenda
;;     (define-key org-agenda-mode-map (kbd "C-c C-r") #'org-review-mark-reviewed)
;;     (add-to-list 'org-agenda-bulk-custom-functions
;;                  '(?R org-review-bulk-mark-reviewed)))

;;; Changes
;;
;; 2026-12-07: (fork) timestamps built without depending on whether
;;             `org-time-stamp-formats' carries brackets; bracketed
;;             property values parsed; `org-review-mark-reviewed',
;;             `org-review-bulk-mark-reviewed', `org-review-prompt-next-date',
;;             `org-review-log-into-drawer', `org-review-after-review-hook',
;;             `org-review-state-delays', `org-review-state-mode',
;;             `org-review-entry-delay'
;; 2025-04-16: expand `org-review-sets-next-date' with 'only-future option
;; 2025-04-14: add `org-review-unreviewed' to review never reviewed entries
;; 2022-04-11: systematically insert name of week day in date
;; 2016-08-18: better detection of org-agenda buffers
;; 2014-05-08: added the ability to specify next review dates

;;; Code:

(require 'org)
(require 'org-agenda)

;;; User variables:

(defgroup org-review nil
  "Org review scheduling."
  :tag "Org Review Schedule"
  :group 'org)

(defcustom org-review-last-timestamp-format 'naked
  "Timestamp format for last review properties."
  :type '(radio (const naked)
                (const inactive)
                (const active))
  :group 'org-review)

(defcustom org-review-next-timestamp-format 'naked
  "Timestamp format for next review properties."
  :type '(radio (const naked)
                (const inactive)
                (const active))
  :group 'org-review)

(defcustom org-review-last-property-name "LAST_REVIEW"
  "The name of the property for the date of the last review."
  :type 'string
  :group 'org-review)

(defcustom org-review-delay-property-name "REVIEW_DELAY"
  "The name of the property for setting the delay before the next review."
  :type 'string
  :group 'org-review)

(defcustom org-review-next-property-name "NEXT_REVIEW"
  "The name of the property for setting the date of the next review."
  :type 'string
  :group 'org-review)

(defcustom org-review-delay "+1m"
  "Time span between the date of last review and the next one.
The default value for this variable (\"+1m\") means that entries
will be marked for review one month after their last review.

If the review delay cannot be retrieved from the entry, its TODO
state (see `org-review-state-delays') or the subtree above, this
delay is used."
  :type 'string
  :group 'org-review)

(defcustom org-review-sets-next-date t
  "Indicates whether marking a project as reviewed automatically
sets the next NEXT_REVIEW according to the current date and
REVIEW_DELAY."
  :type '(radio (const :tag "Always insert next review date" t)
                (const :tag "Only insert next review date if after current next review date" only-future)
                (const :tag "Never insert next review date" nil))
  :group 'org-review)

(defcustom org-review-unreviewed nil
  "Indicates whether an unreviewed entry (with neither LAST_REVIEW nor
NEXT_REVIEW properties) should be reviewed."
  :type 'boolean
  :group 'org-review)

(defcustom org-review-prompt-next-date t
  "When non-nil, `org-review-mark-reviewed' asks for the next review date.
The computed date is prefilled, so RET accepts it.  When a date is
asked for, it is always written, whatever `org-review-sets-next-date'
says.  Set it to nil to take the computed date without a prompt."
  :type 'boolean
  :group 'org-review)

(defcustom org-review-log-into-drawer nil
  "When non-nil, marking an entry reviewed adds a line to its log.
The line goes where Org puts state-change notes, so it lands in the
drawer named by `org-log-into-drawer' when that is set."
  :type 'boolean
  :group 'org-review)

(defcustom org-review-state-delays nil
  "Alist of (TODO-STATE . DELAY) tying review dates to TODO states.
With `org-review-state-mode' on, entering TODO-STATE sets NEXT_REVIEW
to today plus DELAY (for example \"+14d\"), and leaving it removes
NEXT_REVIEW.  DELAY is also the review delay of an entry in that
state, unless the entry sets REVIEW_DELAY itself."
  :type '(alist :key-type (string :tag "TODO state")
                :value-type (string :tag "Delay"))
  :group 'org-review)

(defcustom org-review-interactive-commands
  '(org-todo org-agenda-todo org-shiftright org-shiftleft
    org-shiftcontrolright org-shiftcontrolleft
    org-agenda-todo-nextset org-agenda-todo-previousset)
  "Commands after which a state change counts as interactive.
`org-review-state-mode' asks for the review date only after these;
other state changes (bulk agenda actions, triggers, batch runs) get
the default date silently."
  :type '(repeat function)
  :group 'org-review)

(defvar org-review-after-review-hook nil
  "Hook run after an entry is marked reviewed.
It runs with point on the entry's heading, in its buffer.")

;;; Functions:

(defun org-review--naked-format ()
  "Date format without brackets, whatever `org-time-stamp-formats' holds.
Org 9.6 dropped the brackets from that variable; older versions
have them."
  (replace-regexp-in-string "[][<>]" "" (car org-time-stamp-formats)))

(defun org-review--format-date (&optional time)
  "TIME (default now) as a naked date string, such as \"2026-12-07 Mon\"."
  (format-time-string (org-review--naked-format) time))

(defun org-review--parse-date (string)
  "Parse a property value STRING (naked, [inactive] or <active>) to a time."
  (org-read-date nil t (string-trim string "[[<[:space:]]+" "[]>[:space:]]+")))

(defun org-review--pom ()
  "The entry to act on: the agenda entry at point, or point."
  (if (derived-mode-p 'org-agenda-mode)
      (or (org-get-at-bol 'org-hd-marker)
          (org-get-at-bol 'org-marker)
          (org-agenda-error))
    (point)))

(defun org-review-last-planned (last delay)
  "Computes the next planned review, given the LAST review
date (in string format) and the review DELAY (in string
format)."
  ;; `org-read-date' gives both LAST and the DELAY target the current time
  ;; of day, so the difference below is a whole number of days.
  (let ((lt (org-review--parse-date last))
        (ct (current-time)))
    (time-add lt (time-subtract (org-read-date nil t delay) ct))))

;;;###autoload
(defun org-review-last-review-prop (&optional pos)
  "Return the value of the last review property of the headline
at position POS, or the current headline if POS is not given."
  (org-entry-get (or pos (point)) org-review-last-property-name))

;;;###autoload
(defun org-review-next-review-prop (&optional pos)
  "Return the value of the review date property of the headline
at position POS, or the current headline if POS is not given."
  (org-entry-get (or pos (point)) org-review-next-property-name))

(defun org-review-review-delay-prop (&optional pos)
  "Return the value of the review delay property of the headline
at position POS, or the current headline if POS is not given,
considering inherited properties."
  (org-entry-get (or pos (point)) org-review-delay-property-name t))

(defun org-review-entry-delay (&optional pos)
  "The review delay of the entry at POS (default point).
In order: the entry's own REVIEW_DELAY; the delay of its TODO state
in `org-review-state-delays'; an inherited REVIEW_DELAY;
`org-review-delay'."
  (let ((pos (or pos (point))))
    (or (org-entry-get pos org-review-delay-property-name nil)
        (cdr (assoc (org-entry-get pos "TODO") org-review-state-delays))
        (org-review-review-delay-prop pos)
        org-review-delay)))

(defun org-review-toreview-p (&optional pos)
  "Check if the entry at point should be marked for review.
Return nil if the entry does not need to be reviewed. Otherwise
return the date when the entry was first scheduled to be
reviewed.

If there is a next review date, consider it. Otherwise, if there
is a last review date, use it to compute the date of the next
review (adding the delay from `org-review-entry-delay'). If
there is no next review date and no last review date, return
the value of `org-review-unreviewed'."
  (let* ((lp (org-review-last-review-prop pos))
	 (np (org-review-next-review-prop pos))
	 (nextreview
	  (cond
	   (np (org-review--parse-date np))
	   (lp (org-review-last-planned lp (org-review-entry-delay pos)))
	   (t (when org-review-unreviewed 0)))))
    (and nextreview
	 (time-less-p nextreview (current-time))
         nextreview)))

(defun org-review-insert-date (propname fmt date)
  "Insert the DATE under property PROPNAME, in the format
specified by FMT.  DATE is a naked date string; brackets it
already carries are dropped first."
  (let ((date (string-trim date "[[<]+" "[]>]+")))
    (org-entry-put
     (org-review--pom)
     propname
     (cond
      ((eq fmt 'inactive)
       (concat "[" date "]"))
      ((eq fmt 'active)
       (concat "<" date ">"))
      (t date)))))

(defun org-review-get-prop (propname)
  "Return the value of property PROPNAME in both org-mode and
org-agenda-mode."
  (org-entry-get (org-review--pom) propname))

(defun org-review-get-date (propname)
  "Return the date associated to the property PROPNAME, and 0 if there is
no such property."
  (let ((prop-date (org-review-get-prop propname)))
    (if prop-date (org-review--parse-date prop-date)
      0)))

;;;###autoload
(defun org-review-insert-last-review (&optional prompt)
  "Insert the current date as last review. If prefix argument:
prompt the user for the date. If `org-review-sets-next-date' is set to
t, insert a next review date. If `org-review-sets-next-date' is set to
`only-future', insert a next review date only if it is in the future of
the current next review date."
  (interactive "P")
  (let ((ts (org-review--format-date (when prompt (org-read-date nil t)))))
    (org-review-insert-date org-review-last-property-name
			    org-review-last-timestamp-format
			    ts)
    (let ((new-next-review-date
           (org-review-last-planned
            ts
            (org-review-entry-delay (org-review--pom)))))
      (when
          (or (eq org-review-sets-next-date t)
              (and (eq org-review-sets-next-date 'only-future)
                   (time-less-p (org-review-get-date org-review-next-property-name)
                                new-next-review-date)))
        (org-review-insert-date
         org-review-next-property-name
         org-review-next-timestamp-format
         (org-review--format-date new-next-review-date))))))

;;;###autoload
(defun org-review-insert-next-review ()
  "Prompt the user for the date of the next review, and insert
it as a property of the headline."
  (interactive)
  (org-review-insert-date org-review-next-property-name
			  org-review-next-timestamp-format
			  (org-review--format-date (org-read-date nil t))))

(defun org-review--read-next (default)
  "Ask for the next review date, with DEFAULT (a time) prefilled."
  (org-read-date nil t nil "Next review: " default))

(defun org-review--put-time (propname fmt time)
  "Write TIME as a date under PROPNAME of the entry at point, in FMT."
  (let ((date (org-review--format-date time)))
    (org-entry-put nil propname
                   (pcase fmt
                     ('inactive (concat "[" date "]"))
                     ('active (concat "<" date ">"))
                     (_ date)))))

(defun org-review--log (next note)
  "Add a review line to the log of the entry at point.
NEXT is the next review time or nil; NOTE an optional string."
  (save-excursion
    (org-back-to-heading t)
    (goto-char (org-log-beginning t))
    (insert "- Reviewed"
            (if next (concat ", next review " (org-review--format-date next)) "")
            " "
            (format-time-string (org-time-stamp-format t t))
            (if (org-string-nw-p note) (concat " \\\\\n  " (string-trim note)) "")
            "\n")))

(defun org-review--mark (pom prompt note)
  "Mark the entry at POM reviewed.
PROMPT non-nil asks for the next date; NOTE is logged with the review."
  (org-with-point-at pom
    (org-back-to-heading t)
    (let* ((now (current-time))
           (default (time-add now (time-subtract
                                   (org-read-date nil t (org-review-entry-delay))
                                   now)))
           (next (cond
                  (prompt (org-review--read-next default))
                  ((eq org-review-sets-next-date t) default)
                  ((and (eq org-review-sets-next-date 'only-future)
                        (let ((np (org-review-next-review-prop)))
                          (or (null np)
                              (time-less-p (org-review--parse-date np) default))))
                   default))))
      (org-review--put-time org-review-last-property-name
                            org-review-last-timestamp-format now)
      (when next
        (org-review--put-time org-review-next-property-name
                              org-review-next-timestamp-format next))
      (when org-review-log-into-drawer
        (org-review--log next note))
      (run-hooks 'org-review-after-review-hook)
      next)))

;;;###autoload
(defun org-review-mark-reviewed (&optional with-note)
  "Mark the entry at point reviewed, in an Org buffer or the agenda.
Sets LAST_REVIEW to today and the next review date (asked for when
`org-review-prompt-next-date' is non-nil, with today plus the
entry's delay prefilled).  With `org-review-log-into-drawer', logs
the review; with a prefix argument WITH-NOTE, asks for a note to
log with it."
  (interactive "P")
  (let* ((note (when with-note (read-string "Review note: ")))
         (next (org-review--mark (org-review--pom)
                                 org-review-prompt-next-date note)))
    (message "Reviewed%s%s"
             (if next (concat "; next review " (org-review--format-date next)) "")
             (if (derived-mode-p 'org-agenda-mode) " (g refreshes the agenda)" ""))))

;;;###autoload
(defun org-review-bulk-mark-reviewed ()
  "Mark the agenda entry at point reviewed without prompts.
For `org-agenda-bulk-custom-functions': each entry gets its own
default next date."
  (org-review--mark (org-review--pom) nil nil))

;;;###autoload
(defun org-review-agenda-skip ()
  "To be used as an argument of `org-agenda-skip-function' to
skip entries that are not scheduled to be reviewed. This function
does not move the point; it returns nil if the entry is to be
kept, and the position to continue the search otherwise."
  (and (not (org-review-toreview-p))
       (org-with-wide-buffer (or (outline-next-heading) (point-max)))))

(defun org-review-compare (a b)
  "Compares the date of scheduled review for the two agenda
entries, to be used with `org-agenda-cmp-user-defined'. Returns
+1 if A has been scheduled for longer and -1 otherwise."
  (let* ((ma (or (get-text-property 0 'org-marker a)
                 (get-text-property 0 'org-hd-marker a)))
         (mb (or (get-text-property 0 'org-marker b)
                 (get-text-property 0 'org-hd-marker b)))
	 (ra (org-review-toreview-p ma))
	 (rb (org-review-toreview-p mb)))
    (if (time-less-p ra rb) 1 -1)))

;;; Review dates tied to TODO states

(defvar org-state)
(defvar org-last-state)

(defvar org-review--pending nil
  "Marker on an entry whose review date is asked for after its note.")

(defun org-review--interactive-change-p ()
  "Non-nil when the current state change was made by the user directly."
  (and (not noninteractive)
       (not executing-kbd-macro)
       (memq this-command org-review-interactive-commands)))

(defun org-review--state-changed ()
  "Set or clear NEXT_REVIEW after a TODO state change.
For `org-after-todo-state-change-hook'."
  (let ((new (assoc org-state org-review-state-delays))
        (old (assoc org-last-state org-review-state-delays)))
    (cond
     (new
      (let ((default (org-read-date nil t (cdr new))))
        ;; The default is written at once, so an aborted note or a
        ;; declined prompt still leaves a date.
        (org-review--put-time org-review-next-property-name
                              org-review-next-timestamp-format default)
        (when (org-review--interactive-change-p)
          (if (and (bound-and-true-p org-log-setup)
                   (eq org-log-note-purpose 'state)
                   (equal org-log-note-state org-state))
              ;; A state note is about to be taken: ask after it.
              (setq org-review--pending (point-marker))
            (org-review--prompt-at (point-marker))))))
     (old
      (org-entry-delete nil org-review-next-property-name)))))

(defun org-review--prompt-at (marker)
  "Ask for the next review date of the entry at MARKER and write it."
  (when (and (markerp marker) (marker-buffer marker))
    (org-with-point-at marker
      (let* ((np (org-review-next-review-prop))
             (default (if np (org-review--parse-date np) (current-time))))
        (org-review--put-time org-review-next-property-name
                              org-review-next-timestamp-format
                              (org-review--read-next default))))
    (set-marker marker nil)))

(defun org-review--note-stored ()
  "After a state note, ask for the pending entry's review date.
For `org-after-note-stored-hook'.  The prompt runs once the command
has finished, so it does not interleave with the note machinery."
  (when (and org-review--pending
             (eq org-log-note-purpose 'state)
             (eq (marker-buffer org-review--pending) (current-buffer))
             (= (save-excursion (org-back-to-heading t) (point))
                (org-with-point-at org-review--pending
                  (org-back-to-heading t) (point))))
    (let ((m org-review--pending))
      (setq org-review--pending nil)
      (run-at-time 0 nil #'org-review--prompt-at m))))

;;;###autoload
(define-minor-mode org-review-state-mode
  "Tie review dates to the TODO states in `org-review-state-delays'.
Entering such a state sets NEXT_REVIEW to today plus its delay.  When
the change was interactive (see `org-review-interactive-commands'),
the date is asked for, prefilled, after any state note.  Leaving the
state removes NEXT_REVIEW."
  :global t
  :group 'org-review
  (if org-review-state-mode
      (progn
        (add-hook 'org-after-todo-state-change-hook #'org-review--state-changed)
        (add-hook 'org-after-note-stored-hook #'org-review--note-stored))
    (remove-hook 'org-after-todo-state-change-hook #'org-review--state-changed)
    (remove-hook 'org-after-note-stored-hook #'org-review--note-stored)
    (setq org-review--pending nil)))

(provide 'org-review)

;;; org-review.el ends here
