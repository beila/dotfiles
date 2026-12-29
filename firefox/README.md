https://wiki.debian.org/DefaultWebBrowser#Default_for_foreign_programs_.28user-specific.29

Some applications use xdg-open (part of xdg-utils). xdg-settings can be used to both get and change the default browser. Local settings can also be found in the users' home in ~/.config/mimeapps.list.

```
$ xdg-settings get default-web-browser
chromium.desktop

$ xdg-settings set default-web-browser firefox-esr.desktop
```

Also, you should change mimeapps.list since some applications don't follow x-www-browser:

```
$ cat ~/.config/mimeapps.list
[Default Applications]
x-scheme-handler/http=google-chrome.desktop
x-scheme-handler/https=google-chrome.desktop

[Added Associations]
x-scheme-handler/http=google-chrome.desktop
x-scheme-handler/https=google-chrome.desktop
```

The Firefox container launcher uses the main domain for DNS names with a
public suffix and the hostname for addresses like `127.0.0.1` or `localhost`.
URLs on different ports of the same host share a container.

Open the Tree Style Tab options. Set **Container** under **New tab from Other
Applications** to **(no control)**. The container opener creates the destination
tab and closes its temporary tab. Inheriting the current tab's container can
interfere with that handoff and leave a blank tab. The Tree Style Tab settings
export includes this preference.
