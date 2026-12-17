# Renamer — App Store listing

The listing for 1.1 (the first version on the store; 1.0 to 1.0.3 were withdrawn from review and replaced), kept here as the source of truth. Uploaded by `Tools/appstore.mjs`
(metadata, screenshots, build attachment, submission). The app record itself has to be created
by hand in App Store Connect (My Apps › + › New App: macOS, bundle ID fm.beard.Renamer, SKU
Renamer); the API cannot do that.

## App Information

- **Name:** Renamer: Smart File Names
- **Subtitle (30):** Name files by what's in them
- **Bundle ID:** fm.beard.Renamer (Mac)
- **SKU:** Renamer
- **Primary category:** Utilities
- **Secondary category:** Productivity
- **Content rights:** Does not contain, show, or access third-party content
- **Age rating:** 4+ (no questionnaire items apply)
- **Price:** Free, all territories except China mainland (`node Tools/appstore.mjs exclude CHN`;
  Apple Intelligence is not available there)
- **App Compliance (China mainland):** Security Assessment: No. AI Generated or Synthetic
  Content: No. Answered on the basis that the app is not offered in China mainland.
- **Copyright:** 2026 Stephen Robles
- **Privacy Policy URL:** https://beard.fm/app/renamer/privacy/
- **Support URL:** https://beard.fm/app/support/?app=renamer
- **Marketing URL:** https://beard.fm/app/renamer/
- **App privacy:** Data Not Collected

## Version Information (1.3)

**Promotional text (170):**
Turn IMG_4417 and scan0042 into names you can find. Renamer reads each file on your Mac with Apple Intelligence and names it for what's inside. Nothing leaves your Mac.

**Description (4000):**
Renamer gives your files names that say what they are. It reads each file with the Apple Intelligence model built into your Mac and renames it from its contents: IMG_4417.heic becomes King Penguin.heic, scan0042.pdf becomes Invoice for Water Heater Replacement.pdf, New Recording 12.m4a becomes Reminder to Call Dentist.m4a.

Everything happens on your Mac. No file, and no file name, is ever sent anywhere.

RENAME A WHOLE FOLDER
• Choose a folder, or drop one on the window, and Renamer suggests a name for every file in it
• Look the names over first: uncheck anything you'd rather leave, or edit a name, then rename
• Include the folders inside it, or just the top level
• Number the files in sequence: 001, 002, 003, by current name, date created or date taken
• Want different names? Run a folder again whenever you like
• Changed your mind? Undo puts every file back

WATCH YOUR FOLDERS
• Add Downloads, your screenshots folder or any other, and new files are renamed as they arrive
• Files that arrive while Renamer isn't running are renamed the next time it opens
• Files that were already there are left alone, and so is anything you rename yourself
• Give any folder its own naming: style, length, date, instructions and kinds of file
• See what was renamed lately and undo any of it

IT READS WHAT'S INSIDE
• Photos, screenshots and graphics: what they show, and any text in them
• PDFs: their text, or the first page when it's a scan
• Documents: text, Markdown, RTF, Word, Pages, Keynote, Numbers, Excel, PowerPoint, CSV and web pages
• Subtitles, captions and lyrics: SRT, VTT, ASS and more, named from their words
• Saved emails, calendar events and contact cards
• Voice memos and other recordings: what is said in them
• Video: a frame, and what is said

NAMES THE WAY YOU LIKE THEM
• Title Case, Sentence case, lowercase-with-hyphens or lowercase_with_underscores
• Short, medium or long
• Add the date at the start or the end, as 2026-12-09 or compact 20261209
• Give your own instructions, such as "Start invoices with the company name"

CAREFUL BY DESIGN
• The file extension is never changed and nothing is ever overwritten
• Apps, archives and source code are never renamed
• Lives in the menu bar, with your choice of menu bar icon and an optional Dock icon, and can open at login

Renamer requires macOS 26 or later on a Mac with Apple silicon, with Apple Intelligence turned on.

**What's New (4000):**
• Number files in sequence. Turn it on in Rename Folder and names come out 001, 002, 003, in order and with no gaps. Choose the first number, how many digits, which end of the name, and whether they follow the current name, the date created or the date taken.
• Longer instructions. Your Instructions in Naming can now run to 4,000 characters, up from 600, with a count of how much you have used.
• Change your mind. Rename Folder now has Include Them next to files Renamer has already named, so you can name a folder again.
• Undo now covers the whole run in very large folders.

**Keywords (100):**
rename,file,batch,ai,organize,downloads,screenshot,pdf,scan,voice memo,folder,watch,tidy,name

## App Review Information

- **Sign-in required:** No
- **Contact:** Stephen Robles (the email is passed to `Tools/appstore.mjs` as `ASC_EMAIL`, not kept here)
- **Notes:**
  Renamer renames files from their contents using the on-device Apple Intelligence model
  (FoundationModels). It needs a Mac with Apple Intelligence turned on; otherwise the window shows
  a banner explaining that and does nothing. To try it: choose Rename Folder, pick a folder with a
  few images or PDFs, click Suggest Names, then Rename, then Undo. Watch Folders adds folders
  (chosen through a standard Open panel and kept with security-scoped bookmarks) whose new arrivals
  are renamed automatically; the sliders button beside a watched folder gives it its own
  naming rules. Settings has Open at Login, the Dock icon switch and the menu bar
  icon. Recordings are transcribed on-device with the Speech framework to
  name them. The app makes no network requests and collects no data.

## Screenshots

Mac (2880 × 1800), in `AppStore/screenshots/`, composed by `swift Tools/make-art.swift` from the
window pictures in `AppStore/windows/`:
- `mac-01-rename.png` — Rename Folder with suggested names
- `mac-02-watch.png` — Watch Folders with recent activity
- `mac-03-naming.png` — the Naming pane
