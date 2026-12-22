-- Mac Mini Client Cage desktop app shell.
-- install.sh compiles this into an app with osacompile.
-- It only hands over to ~/.local/bin/cage; all logic lives there.
-- Keep this file plain ASCII so osacompile reads it the same on every Mac.

on cageCommand()
	return quoted form of ((POSIX path of (path to home folder)) & ".local/bin/cage")
end cageCommand

-- Double-click: set up, unlock, or show the menu.
on run
	do shell script cageCommand() & " gui >/dev/null 2>&1 &"
end run

-- Files dropped on the icon: put them into the vault.
on open droppedItems
	set args to ""
	repeat with oneItem in droppedItems
		set args to args & " " & quoted form of (POSIX path of oneItem)
	end repeat
	do shell script cageCommand() & " gui-drop" & args & " >/dev/null 2>&1 &"
end open
