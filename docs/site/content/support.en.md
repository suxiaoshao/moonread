+++
title = "Moonread Help & Support"
date = 2026-10-17
[extra]
kind = "support"
+++

## Start reading

Moonread reads TXT files you provide, detecting common encodings and chapters automatically; it does not offer an online bookstore. Use Import in Library to choose TXT files from Files, or add a folder you authorize. Tap the reading page to show controls, then use chapters, search, bookmarks, highlights, and notes to navigate. Renaming, moving, and deleting affect real files.

Contents can recognize numbered chapters and separate a volume and chapter title on the same line. Tap a volume to show or hide its chapters. If it has none, tap its title to go to the start of the volume.

## How do I filter a shelf or folder?

Tap Filter and sort at the top right. If you only change the sort order, you can still browse one folder at a time. Filters such as unread status or tags include books in subfolders. Reset the filters and apply the change to return to the original folder.

Save your filters or just a sort order as a virtual shelf from the same panel. A virtual shelf cannot be limited to a subfolder. If you start in one, tap View Entire Shelf, check the results and book count across the shelf, then reopen Filter and sort to save.

Use the Search tab to find a title or author. The filter panel lets you limit your search to one or more shelves. You can open a result without pressing Search on the keyboard. When you return, your results are still there and the keyboard stays closed.

## Why is there space at the end of a chapter?

In Horizontal pages, each chapter in Contents starts on a fresh page. In a two-page spread, the new chapter can start on the right. To read straight through chapter breaks, choose Continuous scroll under Reading Settings → Screen.

## Why do my margins change when I rotate my phone?

Under Reading Settings → Typography, you can hide the chapter, progress, time and battery. In paged mode, you can set separate top margins for when this information is visible or hidden. Both use the same bottom margin. Tap a value to type a number, or use the plus and minus buttons.

Moonread remembers separate margins for phone portrait, phone landscape and large screens. The Duo cover display follows phone orientation. The inner display uses the large-screen settings, as does iPad. Restore Defaults in this section resets only the current group. At zero, text can overlap the camera or home indicator. Moonread only fits whole lines on a page, so a small gap may remain below the last line.

## Reading with VoiceOver and a keyboard {#reader-navigation}

With VoiceOver on, use the rotor to choose chapters or bookmarks, then swipe up or down to move between them. Each option appears when there are items to visit. Choose “Back to original spot” to return or “Read from here” to keep reading at the new location.

With an external keyboard, press ⌘← or ⌘→ in the book to turn a page or scroll one screen. Press ⌘⇧D for Contents, ⌘F to search the book and ⌘[ to go back.

## iCloud or unavailable files

Check in the system Files app that the source is accessible and the file is downloaded. Check your connection, iCloud status, and available storage. Reconnect an external shelf if its permission has expired. Reading-data sync is a separate setting from file sync and is scheduled by the system, not instantaneous. Do not start troubleshooting by uninstalling the app or deleting cloud files.

On a new device, files in My Library sync through iCloud Drive. With reading-data sync on, positions, bookmarks, highlights, and notes sync through your private CloudKit database. Authorize external folders again on the new device. Fonts, typography, and the selected palette stay on each device.

## Do I need to rebuild the index after updating a book?

For folders you added, Moonread automatically rechecks an indexed file when it becomes readable again. Turning off automatic indexing for new books doesn’t change this. A file with the same name can contain different text. Reindexing won’t transfer your old position to the new text.

For a manual check, open More → Build Index on the shelf. Select “Include iCloud files that need downloading or updating” to wait for current copies. If a download fails, check that the file is available and tap Retry Failed Files.

## Reading Positions, Highlights & Notes, and Statistics

If a book’s file has changed, Continue Reading tells you that the contents changed. Open the current version from your library. If the file changes while you’re reading, tap Reopen when prompted. The edited file opens as new content from the beginning; your earlier position, highlights, and notes are not deleted.

## How can I clear book details without losing my place? {#book-information}

Open Settings → Data Management and choose what to remove.

- **Book Information** lets you edit details for books no longer in your library under “Not on Any Shelf.” Tap Select, choose books and tap the trash icon to review the action. Clearing details removes the author, description, tags, manual reading status and custom cover. It keeps files, reading positions, bookmarks, highlights, notes, edits to the table of contents and statistics.
- **Reading data** lets you delete all data for a book, including those details and reading records. It keeps the file. To clear statistics alone, use the statistics settings.

Files with the same text share book details. If reading data sync is on, changes sync to other devices on the same account. To delete the TXT file itself, use the shelf. Deleting the file leaves your reading records intact.

## Optional AI

AI is unavailable in the mainland China App Store storefront. You can turn off AI Features in Settings to hide all AI entry points and stop ongoing requests. Existing connections, conversations, and data-sharing permissions are kept.

Select your own service, connection, and model in AI settings. Supported connections can refresh the available model catalog returned by the service. If a refresh fails, retry. The app explains the destination and data scope before initial sharing; separate search or image services may require separate permission. For connection problems, check the network, provider access, and quota. You can withdraw permission for future sharing in connection settings.

Tap the page, then the moon bubble to ask about a book. Depending on the question and model, you may get an interactive character map or flashcards. If the assistant links to a passage, tap it to check the text, then return to the conversation.

Choose a supported service separately for Web Search. With your permission, the query goes to that service. The sources beside a reply distinguish pages cited in the search answer from other results. Tap a link to open it.

## Support Moonread

Tips in Settings are optional, repeatable purchases that unlock no content or features. Retry later if products are unavailable. Cancelling a purchase does not make a tip. A pending approval or network operation is not proof of payment failure; follow Apple's purchase status. Consumable tips do not create a restorable entitlement. Request refunds through [Apple](https://reportaproblem.apple.com/).

## Report a problem

Email the app version, iOS version, device model, steps, expected result, and actual result. Redact private book titles, passages, conversations, and account information in screenshots. Do not send entire books, databases, or system logs unless a specific, limited diagnostic request has been agreed. We do not ask for passwords, verification codes, payment details, or keys. See the [Privacy Policy](@/privacy.en.md) or contact suxiaoshao@gmail.com for privacy questions.

Moonread is open source under the MIT License. The code is on [GitHub](https://github.com/suxiaoshao/moonread), where you can also [open an issue](https://github.com/suxiaoshao/moonread/issues).

Touch and hold an AI reply and choose “Send Feedback About This Reply” to open an email draft with the selected reply, app version, provider, and model. Review and edit it before sending. If no mail account is configured, copy the contents into your preferred email app.

## Organizing book information

Import or export book information files in Data Management. Edit an exported copy or generate a new file from local TXT files using the public format—no prior export is required. Review each change before importing. This is separate from reading-data backups, which keep positions, bookmarks, highlights, notes, and statistics, can run on a schedule with Shortcuts, and let you preview which books will change before importing. See [Book information exchange](@/metadata-format.en.md) for the format, safety boundaries and agent skill.
