#Requires -Version 5.1

function Invoke-ConsolePicker {
    <#
        Each item supplies Text, Color, and optionally Actions. GetDetails receives the selected
        item and returns a dictionary with Title and ordered Fields. Actions supply Key, Label,
        Invoke, and ExitPicker. Invoke receives the action and the current details (if open), and
        can return a status message. Exit actions run after restoring the console.
    #>
    param([string]$Title, [object[]]$Items, [scriptblock]$GetDetails)

    if (-not $Items -or [Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
        return $false
    }

    $esc = [char]27
    $clear = "$esc[H$esc[2J"
    $selected = 0
    $first = 0
    $exitAction = $null
    $inDetails = $false
    $details = $null
    $status = $null
    $statusColor = 'Green'

    $outputHandle = [IntPtr]::Zero
    [uint32]$originalMode = 0
    if (-not $Host.UI.SupportsVirtualTerminal) {
        try {
            # A Windows console can support VT even when the PowerShell host leaves it disabled.
            if (-not ('PortableSideloader.PickerConsole' -as [type])) {
                Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace PortableSideloader {
    public static class PickerConsole {
        [DllImport("kernel32.dll")]
        public static extern IntPtr GetStdHandle(int handle);
        [DllImport("kernel32.dll")]
        public static extern bool GetConsoleMode(IntPtr handle, out uint mode);
        [DllImport("kernel32.dll")]
        public static extern bool SetConsoleMode(IntPtr handle, uint mode);
    }
}
'@
            }
            $outputHandle = [PortableSideloader.PickerConsole]::GetStdHandle(-11)
            if (-not [PortableSideloader.PickerConsole]::GetConsoleMode($outputHandle, [ref]$originalMode)) {
                return $false
            }
            # Enable processed output and virtual terminal processing.
            if (-not [PortableSideloader.PickerConsole]::SetConsoleMode($outputHandle, ($originalMode -bor 5))) {
                return $false
            }
        } catch {
            Write-Verbose "The picker cannot use this console: $_"
            return $false
        }
    }

    # Use the alternate screen so redraws and details never replace the shell's scrollback.
    try {
        [Console]::Write("$esc[?1049h$esc[?25l")
        while ($true) {
            $width = [Math]::Max(1, [Console]::WindowWidth - 1)
            $item = $Items[$selected]
            $itemActions = if ($item -is [System.Collections.IDictionary]) { $item['Actions'] }
                           elseif ($item.PSObject.Properties['Actions']) { $item.Actions }
            $actions = @{}
            $hint = if ($inDetails) { 'Left Back' } else { 'Up/Down Move   Right Details   Left Exit' }
            $actionHints = @()
            foreach ($action in $itemActions) {
                $actions[$action.Key] = $action
                $actionHints += "$($action.Key) $($action.Label)"
            }

            [Console]::Write($clear)
            if (-not $inDetails) {
                Write-ConsolePickerText -Width $width -Text "$Title ($($selected + 1)/$($Items.Count))" -Color Cyan
            }
            Write-ConsolePickerText -Width $width -Text $hint -Color DarkGray
            if ($actionHints) {
                Write-ConsolePickerText -Width $width -Text ($actionHints -join '   ') -Color DarkGray
            }
            if ($status) { Write-ConsolePickerText -Width $width -Text $status -Color $statusColor }
            if ($inDetails) {
                if ($details) { Write-ConsolePickerDetails -Details $details }
            } else {
                $rows = [Math]::Max(1, [Console]::WindowHeight - 4 - [int][bool]$actionHints)
                $first = [Math]::Min($first, $selected)
                $first = [Math]::Max($first, $selected - $rows + 1)
                $first = [Math]::Min($first, [Math]::Max(0, $Items.Count - $rows))
                $last = [Math]::Min($Items.Count - 1, $first + $rows - 1)
                for ($i = $first; $i -le $last; $i++) {
                    $row = $Items[$i]
                    $marker = if ($i -eq $selected) { '> ' } else { '  ' }
                    Write-ConsolePickerText -Width $width -Text "$marker$($row.Text)" -Color $row.Color -Selected:($i -eq $selected)
                }
            }

            $navigation = @('LeftArrow', 'Escape', 'Q')
            if (-not $inDetails) { $navigation += @('UpArrow', 'DownArrow', 'RightArrow', 'Enter') }
            do {
                $key = [string][Console]::ReadKey($true).Key
            } until ($key -in $navigation -or $actions.ContainsKey($key))

            $status = $null
            $statusColor = 'Green'
            if ($actions.ContainsKey($key)) {
                $action = $actions[$key]
                if ($action.ExitPicker) {
                    $exitAction = $action
                    break
                }
                try {
                    $status = & $action.Invoke $action $details
                } catch {
                    $status = $_.Exception.Message
                    $statusColor = 'Red'
                }
                continue
            }

            switch ($key) {
                'UpArrow'   { $selected = [Math]::Max(0, $selected - 1) }
                'DownArrow' { $selected = [Math]::Min($Items.Count - 1, $selected + 1) }
                'Q'         { return $true }
                { $_ -in 'LeftArrow', 'Escape' } {
                    if (-not $inDetails) { return $true }
                    $inDetails = $false
                    $details = $null
                }
                { $_ -in 'RightArrow', 'Enter' } {
                    [Console]::Write($clear)
                    Write-ConsolePickerText -Text 'Loading details...' -Color DarkGray
                    $inDetails = $true
                    try {
                        $details = & $GetDetails $item
                    } catch {
                        $status = "Could not load details: $($_.Exception.Message)"
                        $statusColor = 'Red'
                    }
                }
            }
        }
    } finally {
        try {
            [Console]::Write("$esc[?25h$esc[?1049l")
        } finally {
            if ($outputHandle -ne [IntPtr]::Zero) {
                $null = [PortableSideloader.PickerConsole]::SetConsoleMode($outputHandle, $originalMode)
            }
        }
    }
    $null = & $exitAction.Invoke $exitAction $details
    return $true
}

function Write-ConsolePickerDetails {
    param($Details)

    [Console]::WriteLine()
    Write-ConsolePickerText -Text $Details.Title -Color Cyan
    [Console]::WriteLine()
    foreach ($label in $Details.Fields.Keys) {
        $value = $Details.Fields[$label]
        if (-not $value) { continue }
        Write-ConsolePickerText -Text ('  {0}  ' -f $label.PadRight(11)) -Color Yellow -NoNewline
        Write-ConsolePickerText -Text $value
    }
}

function Write-ConsolePickerText {
    param([string]$Text, [int]$Width, [ConsoleColor]$Color = 'White', [switch]$Selected, [switch]$NoNewline)

    $Text = $Text -replace '[\p{Cc}\p{Zl}\p{Zp}]', ' '
    if ($Width -gt 0 -and $Text.Length -gt $Width) { $Text = $Text.Substring(0, $Width) }
    $style = if ($Selected) { '30;106' } else {
        switch ($Color) {
            'Green'    { '92' }
            'Cyan'     { '96' }
            'Yellow'   { '93' }
            'DarkGray' { '90' }
            'Red'      { '91' }
            default    { '39' }
        }
    }
    $esc = [char]27
    [Console]::Write("$esc[${style}m$Text$esc[0m")
    if (-not $NoNewline) { [Console]::WriteLine() }
}
