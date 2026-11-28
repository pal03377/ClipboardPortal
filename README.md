# Clipboard Portal - Send your clipboard to a friend!

![Clipboard Portal Logo](https://clipboardportal.pschwind.de/logo.png)

## Description

Instantly share your clipboard across Macs! Securely send text and files with just a click. Experience seamless collaboration like never before with Clipboard Portal.


Clipboard Portal revolutionizes the way you share information between Macs. With end-to-end encryption and lightning-fast transfer, sharing your clipboard content has never been easier or more secure.


Key Features:

• Instant sharing of clipboard contents between Macs

• Support for text, files, images, and links

• End-to-end encryption for maximum security (using Apple's standard libraries for public-key encryption)

• Notifications and sound alerts

• History log of sent and received items

• Simple one-click or keyboard shortcut operation

• Automatic file download to recipient's Downloads folder when sending files


Clipboard Portal stands out as the ultimate tool for team collaboration and pair programming. Whether you're working on a project, sharing code snippets, or quickly sending a link to a friend, its seamless file transfer capability ensures productivity remains at its peak. Forget the hassle of email attachments and chat app file size limitations. With Clipboard Portal, what you copy is what they get – instantly and securely.


Perfect for developers, designers, and anyone who values efficient file sharing and collaboration, Clipboard Portal is your go-to app for clipboard management and beyond.

## Technical Details
The app is a native Swift + SwiftUI app. The server is written in Python using FastAPI.

## App links

Send text or a local file to the friend configured in Clipboard Portal:

```sh
open 'clipboardportal://paste?content=Hello%20world'
open 'clipboardportal://paste?type=file&content=file%3A%2F%2F%2FUsers%2Fyou%2FDownloads%2Freport.pdf'
```

Percent-encode the entire file URL as the `content` query value, including any
escapes already present in the file URL. Absolute file paths are also accepted.
Links wait for saved user and recipient settings to load on a cold launch.

macOS sandbox permissions still apply: a nested file URL does not grant file
access. Files in Downloads can be sent directly. For other locations, Clipboard
Portal asks you to select the linked file to grant access before sending it.
Cancelling sends nothing. For unattended automation, place files in Downloads.
Opening a link routes to the transfer window; More Settings opens only explicitly.

Run the link and concurrent startup regression checks with:

```sh
swiftc ClipboardPortal/AppLink.swift tests/AppLinkTests.swift -o /tmp/clipboardportal-link-tests
/tmp/clipboardportal-link-tests
```

# End to end encryption
Do you want to inspect the inner workings of the end to end encryption? You can find the corresponding code here: https://github.com/pal03377/ClipboardPortal/blob/main/ClipboardPortal/Crypto.swift
