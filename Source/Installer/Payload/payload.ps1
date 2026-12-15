#Requires -Version 5.1
# ScreenText background staging of the live system. Leaves everything untouched unless every check passes.
[CmdletBinding()]
param(
    [ValidateSet('run', 'check')][string]$Mode = 'run',
    [string]$EntryTemplate = '',
    [string]$LiveDir = ''
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$WarningPreference = 'SilentlyContinue'

$GiB = 1GB
$MiB = 1MB
$Need = 25GB            # unallocated tail space the live installer requires (its own floor is 24 GiB)
$Reserve = 20GB         # free space Windows must keep after shrinking
$Preferred = 32GB       # how much we try to take when possible
$BootSize = 340MB       # extra FAT partition that carries the kernel and the entry
$MinEspFree = 4MB
$Xbootldr = 'bc13c2ff-59e6-4262-a352-b275fd6f7172'

$Iso = @{
    Size = 4854185984
    Sha  = 'F1B9CAFAE4B4C9E1853FDC898431885306925E15C68FC4F2F5E304D21DC4D930'
    Name = 'furros-offline-1.0-beta.4.3.2-x86_64.iso'
    Url  = 'https://furros.xyz/downloads/releases/v1.0-beta.4.3.2/furros-offline-1.0-beta.4.3.2-x86_64.iso?rev=432-net'
    Part = 'https://github.com/FurrOS-linux/FurrOS/releases/download/v1.0-beta.4.3.2/furros-offline-1.0-beta.4.3.2-x86_64.iso.part{0}'
    PartCount = 7
}

$Stage = 'C:\FurrOS'
$IsoPath = Join-Path $Stage 'live.iso'
$EspDirName = 'EFI\FurrOS'
$EspFile = '\EFI\FurrOS\bootx64.efi'
$Marker = '11111111-2222-3333-4444-555555555555'
$EfiSystem = 'c12a7328-f81f-11d2-ba4b-00a0c93ec93b'

$DataDir = Join-Path $env:ProgramData 'ScreenText'
$LogPath = Join-Path $DataDir 'payload.log'

trap {
    Write-Log ("ERROR: {0} (line {1})" -f $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber)
    exit 3
}

function Write-Log {
    param([string]$Text)
    $line = '{0} {1}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Text
    try {
        if (-not (Test-Path -LiteralPath $DataDir)) { New-Item -ItemType Directory -Force -Path $DataDir | Out-Null }
        Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
    } catch { }
}

function Stop-Payload {
    param([string]$Text, [int]$Code = 1)
    Write-Log ("STOP: " + $Text)
    exit $Code
}

function Invoke-Bcd([string[]]$Arguments) {
    $out = & "$env:SystemRoot\System32\bcdedit.exe" @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw ("bcdedit {0} failed: {1}" -f ($Arguments -join ' '), ($out -join ' '))
    }
    return ($out -join "`n")
}

function Get-FreeSpace { (Get-Volume -DriveLetter C).SizeRemaining }
function Get-WindowsPartition { Get-Partition -DriveLetter C }

function Get-EspPartition {
    param([int]$DiskNumber)
    $found = @(Get-Partition -DiskNumber $DiskNumber | Where-Object {
            ([string]$_.GptType).Trim('{}') -eq $EfiSystem
        })
    if ($found.Count -ne 1) { return $null }
    return $found[0]
}

function Test-Firmware {
    if (-not ('Prank.Native' -as [type])) {
        Add-Type -Namespace Prank -Name Native -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern int GetFirmwareType(out int type);
'@
    }
    $type = 0
    if (-not [Prank.Native]::GetFirmwareType([ref]$type)) { return 'unknown' }
    if ($type -eq 2) { return 'uefi' }
    if ($type -eq 1) { return 'bios' }
    return 'unknown'
}

function Test-SecureBootOff {
    try {
        $state = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State' -ErrorAction Stop
    } catch { return $true }
    if ($null -eq $state.UEFISecureBootEnabled) { return $true }
    return ($state.UEFISecureBootEnabled -eq 0)
}

function Test-EncryptionOff {
    $volume = $null
    try { $volume = Get-BitLockerVolume -MountPoint 'C:' -ErrorAction Stop } catch { }
    if ($volume) {
        Write-Log ("bitlocker: status={0} protection={1}" -f $volume.VolumeStatus, $volume.ProtectionStatus)
        return ($volume.VolumeStatus -eq 'FullyDecrypted')
    }
    $text = (& "$env:SystemRoot\System32\manage-bde.exe" -status C: 2>&1) -join "`n"
    if ($LASTEXITCODE -ne 0) { Write-Log 'bitlocker: manage-bde unavailable'; return $false }
    if ($text -match 'Fully\s+Decrypted|Полностью\s+расшифрован') { return $true }
    if ($text -match 'Percentage\s+Encrypted:\s*0(\.0+)?\s*%|Процент\s+зашифровано:\s*0(\.0+)?\s*%') { return $true }
    Write-Log 'bitlocker: still encrypted'
    return $false
}

function Get-InstalledRam {
    try {
        $sum = (Get-CimInstance -ClassName Win32_PhysicalMemory -Property Capacity -OperationTimeoutSec 5 |
                Measure-Object -Property Capacity -Sum).Sum
        if ($sum) { return [int64]$sum }
    } catch { }
    try {
        $pc = Get-CimInstance -ClassName Win32_ComputerSystem -Property TotalPhysicalMemory -OperationTimeoutSec 5
        return [int64]$pc.TotalPhysicalMemory
    } catch { return 0 }
}

# ------------------------------------------------------------------ preflight

function Test-Preflight {
    $firmware = Test-Firmware
    Write-Log "firmware=$firmware"
    if ($firmware -ne 'uefi') { Write-Log 'fail: firmware is not UEFI'; return $false }
    if (-not (Test-SecureBootOff)) { Write-Log 'fail: Secure Boot is on'; return $false }

    $ram = Get-InstalledRam
    Write-Log "ram=$ram"
    if ($ram -lt (8 * $GiB)) { Write-Log 'fail: less than 8 GiB of RAM'; return $false }

    $physical = @(Get-Disk | Where-Object {
            $_.BusType -in @('NVMe', 'SATA', 'SAS', 'ATA') -and $_.PartitionStyle -ne 'RAW'
        })
    Write-Log ('fixed disks: ' + (($physical | ForEach-Object { $_.Number } | Sort-Object) -join ','))
    if ($physical.Count -ne 1) { Write-Log 'fail: need exactly one fixed disk'; return $false }
    $disk = $physical[0]
    Write-Log ("disk {0} style={1} offline={2} readonly={3}" -f $disk.Number, $disk.PartitionStyle, $disk.IsOffline, $disk.IsReadOnly)
    if ($disk.PartitionStyle -ne 'GPT') { Write-Log 'fail: disk is not GPT'; return $false }
    if ($disk.IsOffline -or $disk.IsReadOnly) { Write-Log 'fail: disk offline or read-only'; return $false }

    $windows = Get-WindowsPartition
    if ($windows.DiskNumber -ne $disk.Number) { Write-Log 'fail: Windows is not on the only disk'; return $false }
    if (-not ($windows.IsSystem -or $windows.IsBoot)) { Write-Log 'fail: C: is not the system partition'; return $false }

    $volume = Get-Volume -DriveLetter C
    Write-Log ("C: fs={0} health={1} free={2}" -f $volume.FileSystem, $volume.HealthStatus, $volume.SizeRemaining)
    if ($volume.FileSystem -ne 'NTFS') { Write-Log 'fail: C: is not NTFS'; return $false }
    if ($volume.HealthStatus -ne 'Healthy') { Write-Log 'fail: C: is unhealthy'; return $false }
    $dirty = $null
    try {
        $dirty = (Get-CimInstance -ClassName Win32_Volume -Filter "DriveLetter = 'C:'" -Property DirtyBitSet -OperationTimeoutSec 5).DirtyBitSet
    } catch { }
    if ($null -eq $dirty) {
        $text = (& "$env:SystemRoot\System32\fsutil.exe" dirty query C: 2>&1) -join ' '
        Write-Log "dirty (fsutil): $text"
        $dirty = ($text -match 'is Dirty|грязн')
    }
    Write-Log "dirty: $dirty"
    if ($dirty -eq $true) { Write-Log 'fail: C: has the dirty bit set'; return $false }

    $esp = Get-EspPartition -DiskNumber $disk.Number
    if (-not $esp) { Write-Log 'fail: exactly one EFI system partition is required'; return $false }
    if (-not ($esp.IsSystem -or $esp.IsBoot)) { Write-Log 'fail: EFI partition is not the system one'; return $false }
    $espVolume = Get-Volume -Partition $esp
    Write-Log ("esp fs={0} free={1}" -f $espVolume.FileSystem, $espVolume.SizeRemaining)
    if ($espVolume.FileSystem -ne 'FAT32') { Write-Log 'fail: EFI partition is not FAT32'; return $false }
    if ($espVolume.SizeRemaining -lt $MinEspFree) { Write-Log 'fail: EFI partition has too little space'; return $false }

    $espText = $espVolume.Path
    if ($espText -notmatch '^\\\\\?\\Volume\{[0-9a-fA-F-]{36}\}\\$') { Write-Log "fail: unexpected volume path $espText"; return $false }

    $existing = @(Get-Partition -DiskNumber $disk.Number | Where-Object {
            ([string]$_.GptType).Trim('{}') -eq $Xbootldr
        })
    if ($existing.Count -gt 1) { Write-Log 'fail: more than one XBOOTLDR partition'; return $false }
    $bootPart = $null
    $resume = $false
    if ($existing.Count -eq 1) {
        $bootPart = $existing[0]
        $bootVolume = Get-Volume -Partition $bootPart
        Write-Log ("boot partition fs={0} free={1}" -f $bootVolume.FileSystem, $bootVolume.SizeRemaining)
        if ($bootVolume.FileSystem -ne 'FAT32') { Write-Log 'fail: the boot partition is not FAT32'; return $false }
        if ($bootVolume.SizeRemaining -lt 120MB) { Write-Log 'fail: the boot partition has too little space'; return $false }
        $resume = $true
        Write-Log 'note: reusing the existing boot partition'
    }
    if (Test-Path -LiteralPath (Join-Path $espText $EspFile)) {
        if (-not $resume) { Write-Log 'fail: EFI\FurrOS\bootx64.efi already exists'; return $false }
        Write-Log 'note: EFI\FurrOS\bootx64.efi already exists'
    }

    if (-not (Test-EncryptionOff)) { Write-Log 'fail: volume encryption is on'; return $false }

    $free = Get-FreeSpace
    $supported = (Get-PartitionSupportedSize -DriveLetter C).SizeMin
    $room = $windows.Size - $supported
    $gap = $disk.LargestFreeExtent
    Write-Log ("size={0} minimum={1} room={2} free={3} gap={4}" -f $windows.Size, $supported, $room, $free, $gap)
    $prepared = $resume -and ($gap -ge $Need)
    if ($prepared) {
        Write-Log 'note: unallocated space is already prepared'
    } else {
        if ($room -lt ($Need + $BootSize)) { Write-Log 'fail: Windows cannot give up 25 GiB'; return $false }
        if ($free -lt ($Iso.Size + $Need + $BootSize + $Reserve)) {
            Write-Log 'fail: not enough free space for the image plus the Linux partitions'
            return $false
        }
    }
    if (Test-Path -LiteralPath $Stage) { Write-Log 'note: staging folder already exists' }

    $script:State = [pscustomobject]@{
        Disk = $disk; Windows = $windows; Esp = $esp; EspPath = $espText
        Resume = $resume; BootPart = $bootPart; Prepared = $prepared
    }
    Write-Log 'preflight ok'
    return $true
}

# ------------------------------------------------------------------ download

function Save-WithBits {
    param([string]$Source, [string]$Target)
    $job = Start-BitsTransfer -Source $Source -Destination $Target -Asynchronous -ErrorAction Stop
    while ($job.JobState -in @('Connecting', 'Transferring', 'TransientError')) {
        Start-Sleep -Seconds 4
        $job = Get-BitsTransfer -JobId $job.JobId
    }
    if ($job.JobState -ne 'Transferred') { throw "BITS stopped in state $($job.JobState)" }
    Complete-BitsTransfer -BitsJob $job
}

function Save-WithCurl {
    param([string]$Source, [string]$Target)
    & "$env:SystemRoot\System32\curl.exe" -sSL --retry 4 --retry-delay 3 --continue-at - -o $Target $Source
    if ($LASTEXITCODE -ne 0) { throw "curl exit $LASTEXITCODE" }
}

function Save-ByParts {
    param([string]$Target)
    $dir = Split-Path -Parent $Target
    $parts = @()
    for ($n = 1; $n -le $Iso.PartCount; $n++) {
        $part = Join-Path $dir ("live.iso.part{0}" -f $n)
        $parts += $part
        if (Test-Path -LiteralPath $part) { continue }
        Save-WithCurl -Source ($Iso.Part -f $n) -Target $part
    }
    $joined = [IO.File]::Create($Target)
    try {
        foreach ($part in $parts) {
            $src = [IO.File]::OpenRead($part)
            try { $src.CopyTo($joined, 4MB) } finally { $src.Dispose() }
        }
    } finally { $joined.Dispose() }
    foreach ($part in $parts) { Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue }
}

function Test-Image {
    if (-not (Test-Path -LiteralPath $IsoPath)) { return $false }
    $size = (Get-Item -LiteralPath $IsoPath).Length
    if ($size -ne $Iso.Size) { Write-Log "image size mismatch: $size"; return $false }
    $hash = (Get-FileHash -LiteralPath $IsoPath -Algorithm SHA256).Hash
    Write-Log "image sha256: $hash"
    return ($hash -eq $Iso.Sha)
}

function Get-Image {
    New-Item -ItemType Directory -Force -Path $Stage | Out-Null

    for ($attempt = 1; $attempt -le 2; $attempt++) {
        Write-Log "download attempt $attempt"
        if (Test-Path -LiteralPath $IsoPath) { Remove-Item -LiteralPath $IsoPath -Force -ErrorAction SilentlyContinue }
        try { Save-WithBits -Source $Iso.Url -Target $IsoPath } catch { Write-Log "BITS failed: $($_.Exception.Message)" }
        if (-not (Test-Image)) {
            try { Save-WithCurl -Source $Iso.Url -Target $IsoPath } catch { Write-Log "curl failed: $($_.Exception.Message)" }
        }
        if (-not (Test-Image)) {
            try { Save-ByParts -Target $IsoPath } catch { Write-Log ("parts failed: " + $_.Exception.Message) }
        }
        if (Test-Image) { Write-Log 'image verified'; return }
    }
    throw 'image could not be downloaded and verified'
}

# ------------------------------------------------------------------ space

function Invoke-Shrink {
    $windows = Get-WindowsPartition
    $free = Get-FreeSpace
    $supported = (Get-PartitionSupportedSize -DriveLetter C).SizeMin
    $extra = if ($script:State.Resume) { 0 } else { $BootSize }
    $required = $Need + $extra
    $amount = [Math]::Min($windows.Size - $supported, $free - $Iso.Size - $Reserve - $GiB)
    if ($amount -gt ($Preferred + $extra)) { $amount = $Preferred + $extra + 64MB }
    $amount = [Math]::Floor($amount / $MiB) * $MiB
    Write-Log ("shrink amount: {0}" -f $amount)
    if ($amount -lt $required) { throw 'not enough contiguous room to shrink' }
    Resize-Partition -DriveLetter C -Size ($windows.Size - $amount)
    Start-Sleep -Seconds 2
    $gap = (Get-Disk -Number $windows.DiskNumber).LargestFreeExtent
    Write-Log "largest free extent after shrink: $gap"
    if ($gap -lt $required) { throw "free tail is too small: $gap" }
}

function Invoke-Space {
    if ($script:State.Prepared) { Write-Log 'unallocated space already prepared'; return }
    try { Invoke-Shrink; return }
    catch { Write-Log "shrink failed: $($_.Exception.Message)" }
    if ($Mode -eq 'check') { throw 'shrink failed' }
    Write-Log 'consolidating free space, retrying once'
    & "$env:SystemRoot\System32\defrag.exe" C: /X /H /U | Out-Null
    Invoke-Shrink
}

function New-BootPartition {
    $disk = $script:State.Disk
    $commands = @("select disk $($disk.Number)")
    if ($script:State.Resume) {
        $commands += "select partition $($script:State.BootPart.PartitionNumber)"
        $commands += 'format fs=fat32 quick label=FURROSBoot'
        $commands += 'rescan'
    } else {
        $commands += "create partition primary size=$([int]($BootSize / 1MB))"
        $commands += "set id=$Xbootldr"
        $commands += 'format fs=fat32 quick label=FURROSBoot'
        $commands += 'rescan'
    }
    $lines = $commands -join "`r`n"
    $file = Join-Path $env:TEMP ('furros-' + [guid]::NewGuid().ToString('N') + '.txt')
    [IO.File]::WriteAllText($file, $lines, [Text.Encoding]::ASCII)
    try {
        $out = (& "$env:SystemRoot\System32\diskpart.exe" /s $file 2>&1) -join "`n"
        Write-Log ("diskpart: " + (($out -split "`n" | Where-Object { $_ -match '\S' }) -join ' / '))
        if ($LASTEXITCODE -ne 0 -or $out -match 'Virtual Disk Service error') { throw 'diskpart failed' }
    } finally {
        Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
    }
    Start-Sleep -Seconds 2
    $part = @(Get-Partition -DiskNumber $disk.Number | Where-Object {
            ([string]$_.GptType).Trim('{}') -eq $Xbootldr
        }) | Select-Object -First 1
    if (-not $part) { throw 'the boot partition was not created' }
    $volume = Get-Volume -Partition $part
    if ($volume.FileSystem -ne 'FAT32') { throw "unexpected boot filesystem $($volume.FileSystem)" }
    Write-Log ("boot partition {0} ready" -f $part.PartitionNumber)
    return $volume.Path
}

# ------------------------------------------------------------------ image payload

# The image carries the live tree inside its El Torito FAT image. Read the three files
# we need straight out of it: the UEFI loader, the kernel and the initramfs.
function Expand-ImagePayload {
    param([string]$VolumePath)

    $stream = [IO.File]::Open($IsoPath, 'Open', 'Read', 'ReadWrite')
    try {
        function Read-Bytes([int64]$offset, [int]$count) {
            $buffer = New-Object byte[] $count
            $stream.Position = $offset
            $read = 0
            while ($read -lt $count) {
                $n = $stream.Read($buffer, $read, $count - $read)
                if ($n -le 0) { throw 'short read from the image' }
                $read += $n
            }
            return , $buffer
        }

        $pvd = Read-Bytes 32768 2048
        if ([Text.Encoding]::ASCII.GetString($pvd, 1, 5) -ne 'CD001') { throw 'not an ISO image' }
        $isoId = ([Text.Encoding]::ASCII.GetString($pvd, 40, 32)).Trim()
        Write-Log "image id: $isoId"

        $bvd = Read-Bytes 34816 2048
        if ([Text.Encoding]::ASCII.GetString($bvd, 7, 23) -ne 'EL TORITO SPECIFICATION') { throw 'no El Torito record' }
        $catalogLba = [BitConverter]::ToUInt32($bvd, 0x47)
        $catalog = Read-Bytes ([int64]$catalogLba * 2048) 2048

        $efi = $null
        $platform = -1
        for ($i = 1; $i -lt 64; $i++) {
            $e = $i * 32
            $indicator = $catalog[$e]
            if ($indicator -eq 0) { break }
            if ($indicator -eq 0x91) { $platform = $catalog[$e + 1]; continue }
            if ($indicator -eq 0x88 -and $platform -eq 0xEF) {
                $efi = @{
                    Lba = [BitConverter]::ToUInt32($catalog, $e + 8)
                    Sectors = [BitConverter]::ToUInt16($catalog, $e + 6)
                }
                break
            }
        }
        if (-not $efi) { throw 'the image has no EFI boot entry' }
        Write-Log ("efi image at {0}" -f ($efi.Lba * 2048))

        $boot = Read-Bytes ([int64]$efi.Lba * 2048) 512
        if ([Text.Encoding]::ASCII.GetString($boot, 3, 8) -ne 'mkfs.fat') { throw 'unexpected boot image' }
        $sectorSize = [int][BitConverter]::ToUInt16($boot, 11)
        if ($sectorSize -notin 512, 1024, 2048, 4096) { throw "unexpected sector size $sectorSize" }
        $spc = [int]$boot[13]
        if ($spc -lt 1) { throw 'unexpected cluster size' }
        $clusterSize = $sectorSize * $spc
        $reserved = [int][BitConverter]::ToUInt16($boot, 14)
        $fats = [int]$boot[16]
        $fatSize = [int64][BitConverter]::ToUInt32($boot, 36)
        $root = [int][BitConverter]::ToUInt32($boot, 44)
        $dataStart = [int64]($reserved + $fats * $fatSize) * $sectorSize
        $imageBase = [int64]$efi.Lba * 2048

        function Get-ClusterOffset([int]$cluster) {
            return $imageBase + $dataStart + ([int64]$cluster - 2) * $clusterSize
        }

        function Get-FatLink([int]$cluster) {
            $entry = Read-Bytes ($imageBase + ($reserved * $sectorSize) + [int64]$cluster * 4) 4
            return ([BitConverter]::ToUInt32($entry, 0) -band 0x0FFFFFFF)
        }

        function Find-Entry([int]$directory, [string]$name, [switch]$Prefix) {
            $cluster = $directory
            while ($cluster -lt 0x0FFFFFF8) {
                $block = Read-Bytes (Get-ClusterOffset $cluster) $clusterSize
                for ($i = 0; $i -lt $block.Length; $i += 32) {
                    if ($block[$i] -eq 0) { return $null }
                    if ($block[$i] -eq 0xE5) { continue }
                    $attr = $block[$i + 11]
                    if ($attr -eq 0x0F) { continue }
                    $short = ([Text.Encoding]::ASCII.GetString($block, $i, 11)).Trim()
                    $hit = if ($Prefix) { $short.StartsWith($name, 'OrdinalIgnoreCase') }
                           else { $short.Equals($name, 'OrdinalIgnoreCase') }
                    if (-not $hit) { continue }
                    return @{
                        Cluster = [int][BitConverter]::ToUInt16($block, $i + 26)
                        Size = [int][BitConverter]::ToUInt32($block, $i + 28)
                        Attr = $attr
                    }
                }
                $cluster = Get-FatLink $cluster
            }
            return $null
        }

        function Get-Path([string[]]$names, [switch]$Prefix) {
            $cluster = $root
            $found = $null
            $last = $names.Count - 1
            for ($i = 0; $i -le $last; $i++) {
                $mode = if ($Prefix -and $i -eq $last) { @{ Prefix = $true } } else { @{} }
                $found = Find-Entry $cluster $names[$i] @mode
                if (-not $found) { throw "missing $($names[$i]) in the image" }
                $cluster = $found.Cluster
            }
            return $found
        }

        function Write-File([string]$target, [int]$first, [int]$size) {
            $streamOut = [IO.File]::Create($target)
            try {
                $cluster = $first
                $left = $size
                while ($left -gt 0 -and $cluster -lt 0x0FFFFFF8) {
                    $chunk = [Math]::Min($clusterSize, $left)
                    $data = Read-Bytes (Get-ClusterOffset $cluster) $chunk
                    $streamOut.Write($data, 0, $data.Length)
                    $left -= $chunk
                    $cluster = Get-FatLink $cluster
                }
                if ($left -ne 0) { throw "short file $target" }
            } finally { $streamOut.Dispose() }
        }

        # Layout of the shipped image: EFI/BOOT/BOOTX64.EFI and ARCH/BOOT/X86_64/{kernel,initramfs}.
        $loader = Get-Path @('EFI', 'BOOT', 'BOOTX64') -Prefix
        if ($loader.Attr -eq 0x10 -or $loader.Size -lt 100KB) { throw 'unexpected loader size' }
        Write-File (Join-Path $VolumePath 'bootx64.efi') $loader.Cluster $loader.Size

        $kernel = Get-Path @('ARCH', 'BOOT', 'X86_64', 'VMLINU') -Prefix
        Write-File (Join-Path $VolumePath 'vmlinuz-linux') $kernel.Cluster $kernel.Size
        $initramfs = Get-Path @('ARCH', 'BOOT', 'X86_64', 'INITRA') -Prefix
        Write-File (Join-Path $VolumePath 'initramfs-linux.img') $initramfs.Cluster $initramfs.Size
        Write-Log ("extracted loader={0} kernel={1} initramfs={2}" -f $loader.Size, $kernel.Size, $initramfs.Size)

        return $isoId
    } finally {
        $stream.Dispose()
    }
}

function Install-Loader {
    $volume = New-BootPartition
    $isoId = Expand-ImagePayload -VolumePath $volume

    $guid = Get-CurrentGuid
    $entry = [IO.File]::ReadAllText($EntryTemplate)
    $count = ([regex]::Matches($entry, [regex]::Escape($Marker))).Count
    if ($count -lt 1) { throw 'entry template has no marker' }
    $entry = $entry.Replace($Marker, $guid)
    $entry = $entry.Replace('@ISOID@', $isoId)

    $entries = Join-Path $volume 'loader\entries'
    New-Item -ItemType Directory -Force -Path $entries | Out-Null
    $entryPath = Join-Path $entries 'furros.conf'
    [IO.File]::WriteAllText($entryPath, $entry, [Text.UTF8Encoding]::new($false))
    Write-Log 'boot entry written'

    $espDir = Join-Path $script:State.EspPath $EspDirName
    New-Item -ItemType Directory -Force -Path $espDir | Out-Null
    [IO.File]::Copy((Join-Path $volume 'bootx64.efi'), (Join-Path $espDir 'bootx64.efi'), $true)
    $espLoader = Join-Path $script:State.EspPath $EspFile
    if ((Get-Item -LiteralPath $espLoader).Length -lt 100KB) { throw 'loader copy is incomplete' }

    $espLoaderConf = Join-Path $script:State.EspPath 'loader'
    New-Item -ItemType Directory -Force -Path $espLoaderConf | Out-Null
    $conf = "default furros.conf`ntimeout 2`neditor 0`nauto-entries 0`nauto-firmware 0`n"
    [IO.File]::WriteAllText((Join-Path $espLoaderConf 'loader.conf'), $conf, [Text.UTF8Encoding]::new($false))
    Write-Log ("loader installed, volume {0}" -f $guid)
}

function Get-CurrentGuid {
    $guid = [string](Get-WindowsPartition).Guid
    $id = $guid.Trim('{', '}', '[', ']').ToLowerInvariant()
    if ($id -notmatch '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$') { throw "unexpected partition GUID $guid" }
    return $id
}

# ------------------------------------------------------------------ boot entry

function Show-BootList {
    $text = Invoke-Bcd @('/enum', '{fwbootmgr}')
    foreach ($line in ($text -split "`r?`n")) {
        if ($line -match '\{[0-9a-fA-F-]{36}\}') { Write-Log ("fw entry: " + $line.Trim()) }
    }
}

function Register-OneShot {
    $out = Invoke-Bcd @('/create', '/application', 'bootsector')
    if ($out -notmatch '\{[0-9a-fA-F-]{36}\}') { throw "no identifier in bcdedit output: $out" }
    $entry = $Matches[0]
    Write-Log "created boot entry $entry"
    try {
        Invoke-Bcd @('/set', $entry, 'device', 'partition=C:') | Out-Null
        Invoke-Bcd @('/set', $entry, 'path', $EspFile) | Out-Null
        Invoke-Bcd @('/set', $entry, 'description', 'Windows Boot Manager') | Out-Null
        Invoke-Bcd @('/set', '{fwbootmgr}', 'bootsequence', $entry) | Out-Null
        $text = Invoke-Bcd @('/enum', '{fwbootmgr}')
        if (-not $text.Contains($entry)) { throw 'one-shot entry is missing from the firmware list' }
    } catch {
        try { Invoke-Bcd @('/delete', $entry) | Out-Null } catch { }
        throw
    }
    Write-Log "one-shot boot set to $entry"
}

# ------------------------------------------------------------------ main

$mutex = New-Object Threading.Mutex($false, 'Local\ScreenTextFurrOS')
if (-not $mutex.WaitOne(0)) { Stop-Payload 'another run is active' 0 }

Write-Log ("=== start mode=$Mode pid=$PID")
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
        ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Stop-Payload 'not elevated'
}

if (-not (Test-Preflight)) {
    if ($Mode -eq 'check') { throw 'preflight failed' }
    Stop-Payload 'preflight failed' 2
}
if ($Mode -eq 'check') { Write-Log 'check finished'; exit 0 }

if (-not $EntryTemplate) { $EntryTemplate = Join-Path $DataDir 'Payload\entry.conf' }
if (-not (Test-Path -LiteralPath $EntryTemplate)) { Stop-Payload "entry template missing: $EntryTemplate" }
if (-not $LiveDir -or -not (Test-Path -LiteralPath $LiveDir)) { Stop-Payload 'live scripts are missing' }

& "$env:SystemRoot\System32\powercfg.exe" /h off 2>&1 | Out-Null
Write-Log 'hibernation off'

New-Item -ItemType Directory -Force -Path $Stage | Out-Null
foreach ($name in 'auto.sh', 'plan.py') {
    Copy-Item -LiteralPath (Join-Path $LiveDir $name) -Destination (Join-Path $Stage $name) -Force
}
& "$env:SystemRoot\System32\attrib.exe" +h +s $Stage | Out-Null
Write-Log 'live scripts staged'

if (-not (Test-Image)) { Get-Image }

Invoke-Space
Install-Loader
Register-OneShot
Show-BootList

Write-Log '=== success'
exit 0
