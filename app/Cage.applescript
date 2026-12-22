-- Mac Mini Client Cage desktop app shell.
-- install.sh compiles this into an app with osacompile.
-- It only hands over to ~/.local/bin/cage; all logic lives there.
-- Keep this file plain ASCII so osacompile reads it the same on every Mac.

on cagePath()
	return (POSIX path of (path to home folder)) & ".local/bin/cage"
end cagePath

-- Check that the script is there and that this Mac's bash can parse it.
-- Without this, a missing or broken script would make a double-click do nothing at all.
on cageIsReady()
	try
		do shell script "/bin/bash -n " & quoted form of cagePath()
		return true
	on error errText
		-- The Chinese sentence says: could not start, please run the installer again.
		set msg to (string id {27809, 33021, 21551, 21160, 12290, 35831, 37325, 26032, 36816, 34892, 19968, 27425, 23433, 35013, 12290})
		display dialog msg & return & return & errText buttons {"OK"} default button 1 with title "Mac Mini Client Cage" with icon stop
		return false
	end try
end cageIsReady

-- Start cage in the background so this app can quit at once.
-- What it prints goes to a log file (it never prints the password).
on startCage(args)
	do shell script "/bin/bash " & quoted form of cagePath() & " " & args & " > \"$HOME/Library/Logs/MacMiniClientCage.log\" 2>&1 &"
end startCage

-- Double-click: set up, unlock, then show the menu.
on run
	if cageIsReady() then startCage("gui")
end run

-- Files dropped on the icon: put them into the vault.
on open droppedItems
	if not cageIsReady() then return
	set args to "gui-drop"
	repeat with oneItem in droppedItems
		set args to args & " " & quoted form of (POSIX path of oneItem)
	end repeat
	startCage(args)
end open
