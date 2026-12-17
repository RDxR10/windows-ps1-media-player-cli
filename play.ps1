param(
    [ValidateRange(0.0, 2.0)]
    [double]$OpusCenterGain = 0.707,
    [ValidateRange(0.0, 2.0)]
    [double]$OpusSurroundGain = 0.707,
    [ValidateRange(0.0, 2.0)]
    [double]$OpusBackCenterGain = 0.5,
    [ValidateRange(0.0, 2.0)]
    [double]$OpusLfeGain = 0.0,
    [ValidateRange(0.0, 1.0)]
    [double]$OpusDownmixGain = 0.45,
    [Parameter(Position = 0, ValueFromRemainingArguments = $true)]
    [string[]]$MediaArgs
)
$Name = ($MediaArgs -join ' ').Trim()

$ErrorActionPreference = 'Stop'
$MediaDir = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($MediaDir)) { $MediaDir = (Get-Location).Path }

$AudioExt = @('.mp3', '.wav', '.flac', '.m4a', '.m4b', '.aac', '.wma', '.ogg', '.oga', '.opus', '.aiff', '.aif', '.aifc', '.alac', '.caf')
$VideoExt = @('.mp4', '.mkv', '.avi', '.mov', '.wmv', '.m4v', '.webm')
$AllExt   = $AudioExt + $VideoExt

$global:CodecHintShown = $false
$global:VideoTempDir   = Join-Path ([System.IO.Path]::GetTempPath()) ("play-ps1-video-" + $PID)
$global:AudioDirectFile = $null

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$mfSource = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Windows.Forms;
using System.Drawing;
using System.IO;
using System.Text;

[ComImport]
[Guid("A714590A-58AF-430A-85BF-44F5EC838D85")]
[InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMFPMediaPlayer
{
    [PreserveSig] int Play();
    [PreserveSig] int Pause();
    [PreserveSig] int Stop();
    [PreserveSig] int FrameStep();

    [PreserveSig] int SetPosition(ref Guid type, IntPtr position);
    [PreserveSig] int GetPosition(ref Guid type, IntPtr position);
    [PreserveSig] int GetDuration(ref Guid type, IntPtr duration);

    [PreserveSig] int SetRate(float rate);
    [PreserveSig] int GetRate(out float rate);
    [PreserveSig] int GetSupportedRates(
        [MarshalAs(UnmanagedType.Bool)] bool forward,
        out float slowest, out float fastest);

    [PreserveSig] int GetState(out int state);

    [PreserveSig] int CreateMediaItemFromURL(
        [MarshalAs(UnmanagedType.LPWStr)] string url,
        [MarshalAs(UnmanagedType.Bool)] bool sync,
        UIntPtr userData, out IntPtr item);

    [PreserveSig] int CreateMediaItemFromObject(
        IntPtr obj,
        [MarshalAs(UnmanagedType.Bool)] bool sync,
        UIntPtr userData, out IntPtr item);

    [PreserveSig] int SetMediaItem(IntPtr item);
    [PreserveSig] int ClearMediaItem();
    [PreserveSig] int GetMediaItem(out IntPtr item);

    [PreserveSig] int GetVolume(out float volume);
    [PreserveSig] int SetVolume(float volume);
    [PreserveSig] int GetBalance(out float balance);
    [PreserveSig] int SetBalance(float balance);
    [PreserveSig] int GetMute(out int mute);
    [PreserveSig] int SetMute(int mute);

    [PreserveSig] int GetNativeVideoSize(IntPtr video, IntPtr aspect);
    [PreserveSig] int GetIdealVideoSize(IntPtr min, IntPtr max);
    [PreserveSig] int SetVideoSourceRect(IntPtr rect);
    [PreserveSig] int GetVideoSourceRect(IntPtr rect);
    [PreserveSig] int SetAspectRatioMode(int mode);
    [PreserveSig] int GetAspectRatioMode(out int mode);
    [PreserveSig] int GetVideoWindow(out IntPtr hwnd);
    [PreserveSig] int UpdateVideo();
    [PreserveSig] int SetBorderColor(int color);
    [PreserveSig] int GetBorderColor(out int color);
    [PreserveSig] int InsertEffect(IntPtr effect, int optional);
    [PreserveSig] int RemoveEffect(IntPtr effect);
    [PreserveSig] int RemoveAllEffects();
    [PreserveSig] int Shutdown();
}


[ComImport]
[Guid("2CD2D921-C447-44A7-A13C-4ADABFC247E3")]
[InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMFAttributes
{
    [PreserveSig] int GetItem(ref Guid key, IntPtr value);
    [PreserveSig] int GetItemType(ref Guid key, out int type);
    [PreserveSig] int CompareItem(ref Guid key, IntPtr value, out int result);
    [PreserveSig] int Compare(IntPtr theirs, int matchType, out int result);
    [PreserveSig] int GetUINT32(ref Guid key, out int value);
    [PreserveSig] int GetUINT64(ref Guid key, out ulong value);
    [PreserveSig] int GetDouble(ref Guid key, out double value);
    [PreserveSig] int GetGUID(ref Guid key, out Guid value);
    [PreserveSig] int GetStringLength(ref Guid key, out int length);
    [PreserveSig] int GetString(ref Guid key, IntPtr value, int size, out int length);
    [PreserveSig] int GetAllocatedString(ref Guid key, out IntPtr value, out int length);
    [PreserveSig] int GetBlobSize(ref Guid key, out int size);
    [PreserveSig] int GetBlob(ref Guid key, IntPtr buffer, int size, out int copied);
    [PreserveSig] int GetAllocatedBlob(ref Guid key, out IntPtr buffer, out int size);
    [PreserveSig] int GetUnknown(ref Guid key, ref Guid iid, out IntPtr value);
    [PreserveSig] int SetItem(ref Guid key, IntPtr value);
    [PreserveSig] int DeleteItem(ref Guid key);
    [PreserveSig] int DeleteAllItems();
    [PreserveSig] int SetUINT32(ref Guid key, int value);
    [PreserveSig] int SetUINT64(ref Guid key, ulong value);
    [PreserveSig] int SetDouble(ref Guid key, double value);
    [PreserveSig] int SetGUID(ref Guid key, ref Guid value);
    [PreserveSig] int SetString(ref Guid key, [MarshalAs(UnmanagedType.LPWStr)] string value);
    [PreserveSig] int SetBlob(ref Guid key, IntPtr buffer, int size);
    [PreserveSig] int SetUnknown(ref Guid key, [MarshalAs(UnmanagedType.IUnknown)] object value);
    [PreserveSig] int LockStore();
    [PreserveSig] int UnlockStore();
    [PreserveSig] int GetCount(out int count);
    [PreserveSig] int GetItemByIndex(int index, out Guid key, IntPtr value);
    [PreserveSig] int CopyAllItems(IntPtr destination);
}

[ComImport]
[Guid("4D645ACE-26AA-4688-9BE1-DF3516990B93")]
[InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMFMediaEngineClassFactory
{
    [PreserveSig] int CreateInstance(int flags, IMFAttributes attributes, out IMFMediaEngine engine);
    [PreserveSig] int CreateTimeRange(out IntPtr range);
    [PreserveSig] int CreateError(out IntPtr error);
}

[ComImport]
[Guid("98A1B0BB-03EB-4935-AE7C-93C1FA0E1C93")]
[InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IMFMediaEngine
{
    [PreserveSig] int GetError(out IntPtr error);
    [PreserveSig] int SetErrorCode(int error);
    [PreserveSig] int SetSourceElements(IntPtr elements);
    [PreserveSig] int SetSource([MarshalAs(UnmanagedType.BStr)] string url);
    [PreserveSig] int GetCurrentSource(out IntPtr url);
    [PreserveSig] ushort GetNetworkState();
    [PreserveSig] int GetPreload();
    [PreserveSig] int SetPreload(int preload);
    [PreserveSig] int GetBuffered(out IntPtr buffered);
    [PreserveSig] int Load();
    [PreserveSig] int CanPlayType([MarshalAs(UnmanagedType.BStr)] string type, out int answer);
    [PreserveSig] ushort GetReadyState();
    [PreserveSig] int IsSeeking();
    [PreserveSig] double GetCurrentTime();
    [PreserveSig] int SetCurrentTime(double time);
    [PreserveSig] double GetStartTime();
    [PreserveSig] double GetDuration();
    [PreserveSig] int IsPaused();
    [PreserveSig] double GetDefaultPlaybackRate();
    [PreserveSig] int SetDefaultPlaybackRate(double rate);
    [PreserveSig] double GetPlaybackRate();
    [PreserveSig] int SetPlaybackRate(double rate);
    [PreserveSig] int GetPlayed(out IntPtr played);
    [PreserveSig] int GetSeekable(out IntPtr seekable);
    [PreserveSig] int IsEnded();
    [PreserveSig] int GetAutoPlay();
    [PreserveSig] int SetAutoPlay(int autoplay);
    [PreserveSig] int GetLoop();
    [PreserveSig] int SetLoop(int loop);
    [PreserveSig] int Play();
    [PreserveSig] int Pause();
    [PreserveSig] int GetMuted();
    [PreserveSig] int SetMuted(int muted);
    [PreserveSig] double GetVolume();
    [PreserveSig] int SetVolume(double volume);
    [PreserveSig] int HasVideo();
    [PreserveSig] int HasAudio();
    [PreserveSig] int GetNativeVideoSize(out uint width, out uint height);
    [PreserveSig] int GetVideoAspectRatio(out uint x, out uint y);
    [PreserveSig] int Shutdown();
    [PreserveSig] int TransferVideoFrame(IntPtr destination, IntPtr source, IntPtr destinationRect, IntPtr borderColor);
    [PreserveSig] int OnVideoStreamTick(out long presentationTime);
}

[StructLayout(LayoutKind.Sequential)]
public struct MFVideoNormalizedRect
{
    public float left;
    public float top;
    public float right;
    public float bottom;
}

[StructLayout(LayoutKind.Sequential)]
public struct RECT
{
    public int left;
    public int top;
    public int right;
    public int bottom;
}

[UnmanagedFunctionPointer(CallingConvention.StdCall)]
public delegate int UpdateVideoStreamDelegate(
    IntPtr self,
    ref MFVideoNormalizedRect source,
    ref RECT destination,
    IntPtr borderColor
);

public static class VideoFillMath
{
    public static MFVideoNormalizedRect CalculateSourceRect(
        uint videoWidth, uint videoHeight, int targetWidth, int targetHeight)
    {
        if (videoWidth == 0 || videoHeight == 0 || targetWidth <= 0 || targetHeight <= 0)
            throw new ArgumentOutOfRangeException("Video and target dimensions must be positive.");

        double sourceAspect = (double)videoWidth / videoHeight;
        double targetAspect = (double)targetWidth / targetHeight;
        MFVideoNormalizedRect source = new MFVideoNormalizedRect
        {
            left = 0f, top = 0f, right = 1f, bottom = 1f
        };

        if (sourceAspect > targetAspect)
        {
            float visibleWidth = (float)(targetAspect / sourceAspect);
            source.left = (1f - visibleWidth) / 2f;
            source.right = 1f - source.left;
        }
        else if (sourceAspect < targetAspect)
        {
            float visibleHeight = (float)(sourceAspect / targetAspect);
            source.top = (1f - visibleHeight) / 2f;
            source.bottom = 1f - source.top;
        }
        return source;
    }
}

[Guid("FEE7C112-E776-42B5-9BBF-0048524E2BD5")]
[InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
[ComVisible(true)]
public interface IMFMediaEngineNotify
{
    [PreserveSig] int EventNotify(int eventCode, UIntPtr param1, int param2);
}

[ComVisible(true)]
[ClassInterface(ClassInterfaceType.None)]
public sealed class MediaEngineNotify : IMFMediaEngineNotify
{
    private NativeMfPlayer owner;
    public MediaEngineNotify(NativeMfPlayer player) { owner = player; }
    public int EventNotify(int eventCode, UIntPtr param1, int param2)
    {
        NativeMfPlayer target = owner;
        if (target != null) target.PostMediaEvent(eventCode, param1, param2);
        return 0;
    }
    public void Detach() { owner = null; }
}


public static class NativeMfAudioEngine
{
    [DllImport("mfplay.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int MFPCreateMediaPlayer(
        string url,
        [MarshalAs(UnmanagedType.Bool)] bool startPlayback,
        int options,
        IntPtr callback,
        IntPtr hwnd,
        out IMFPMediaPlayer player);

    private static IMFPMediaPlayer player;
    private static Guid timeFormat = Guid.Empty;
    private static int volumePercent = 100;

    private static void Check(int hr, string operation)
    {
        if (hr < 0) throw new COMException(operation + " failed: 0x" + hr.ToString("X8"), hr);
    }

    public static void Open(string path)
    {
        Close();
        IMFPMediaPlayer created = null;
        Check(MFPCreateMediaPlayer(path, true, 0, IntPtr.Zero, IntPtr.Zero, out created), "MFPCreateMediaPlayer");
        player = created;
        try { player.SetVolume(volumePercent / 100.0f); } catch { }
    }

    public static void Play()  { if (player != null) Check(player.Play(), "Play"); }
    public static void Pause() { if (player != null) Check(player.Pause(), "Pause"); }
    public static void Stop()  { if (player != null) Check(player.Stop(), "Stop"); }

    public static void Close()
    {
        if (player != null)
        {
            try { player.Stop(); } catch { }
            try { player.Shutdown(); } catch { }
            try { if (Marshal.IsComObject(player)) Marshal.ReleaseComObject(player); } catch { }
            player = null;
        }
    }

    private static long ReadTicks(bool duration)
    {
        if (player == null) return 0;
        IntPtr pv = Marshal.AllocCoTaskMem(24);
        try
        {
            for (int i = 0; i < 24; i++) Marshal.WriteByte(pv, i, 0);
            int hr = duration ? player.GetDuration(ref timeFormat, pv) : player.GetPosition(ref timeFormat, pv);
            if (hr < 0) return 0;
            short vt = Marshal.ReadInt16(pv, 0);
            if (vt != 20 && vt != 21) return 0; // VT_I8 / VT_UI8
            return Marshal.ReadInt64(pv, 8);
        }
        finally { Marshal.FreeCoTaskMem(pv); }
    }

    public static long GetDurationMilliseconds() { return ReadTicks(true) / TimeSpan.TicksPerMillisecond; }
    public static long GetPositionMilliseconds() { return ReadTicks(false) / TimeSpan.TicksPerMillisecond; }

    public static void SetPositionMilliseconds(long milliseconds)
    {
        if (player == null) return;
        long duration = GetDurationMilliseconds();
        if (duration > 0) milliseconds = Math.Max(0, Math.Min(milliseconds, duration));
        else milliseconds = Math.Max(0, milliseconds);
        IntPtr pv = Marshal.AllocCoTaskMem(24);
        try
        {
            for (int i = 0; i < 24; i++) Marshal.WriteByte(pv, i, 0);
            Marshal.WriteInt16(pv, 0, 20); // VT_I8
            Marshal.WriteInt64(pv, 8, checked(milliseconds * TimeSpan.TicksPerMillisecond));
            Check(player.SetPosition(ref timeFormat, pv), "SetPosition");
        }
        finally { Marshal.FreeCoTaskMem(pv); }
    }

    // Remembers the volume so every newly opened track gets it. Returns false if the
    // player rejected the value (for example while a media item is still loading).
    public static bool SetVolume(int percent)
    {
        volumePercent = Math.Max(0, Math.Min(100, percent));
        if (player == null) return true;
        try { return player.SetVolume(volumePercent / 100.0f) >= 0; }
        catch { return false; }
    }

    // MFPlay states: EMPTY=0, STOPPED=1, PLAYING=2, PAUSED=3, SHUTDOWN=4.
    public static int GetState()
    {
        if (player == null) return 0;
        int state;
        Check(player.GetState(out state), "GetState");
        return state;
    }
}

public class NativeMfPlayer
{
    [DllImport("ole32.dll", PreserveSig = true)]
    private static extern int CoInitializeEx(IntPtr reserved, int coInit);
    [DllImport("ole32.dll")]
    private static extern void CoUninitialize();
    [DllImport("ole32.dll", PreserveSig = true)]
    private static extern int CoCreateInstance(ref Guid classId, IntPtr outer, uint context, ref Guid iid,
        [MarshalAs(UnmanagedType.Interface)] out IMFMediaEngineClassFactory factory);
    [DllImport("mfplat.dll", ExactSpelling = true, PreserveSig = true)]
    private static extern int MFStartup(int version, int flags);
    [DllImport("mfplat.dll", ExactSpelling = true, PreserveSig = true)]
    private static extern int MFShutdown();
    [DllImport("mfplat.dll", ExactSpelling = true, PreserveSig = true)]
    private static extern int MFCreateAttributes(out IMFAttributes attributes, int initialSize);
	[DllImport("user32.dll")]
	private static extern bool SetProcessDPIAware();

    private static readonly Guid ClassIdMediaEngineFactory = new Guid("B44392DA-499B-446B-A4CB-005FEAD0E6D5");
    private static readonly Guid IidMediaEngineFactory = new Guid("4D645ACE-26AA-4688-9BE1-DF3516990B93");
    private static readonly Guid IidMediaEngineEx = new Guid("83015EAD-B1E6-40D0-A98A-37145FFE1AD1");
    private static readonly Guid KeyMediaEngineCallback = new Guid("C60381B8-83A4-41F8-A3D0-DE05076849A9");
    private static readonly Guid KeyMediaEnginePlaybackHwnd = new Guid("D988879B-67C9-4D92-BAA7-6EADD446039D");
    private static readonly Guid KeyMediaEngineAudioCategory = new Guid("C8D4C51D-350E-41F2-BA46-FAEBBB0857F6");
    private const int MfVersion = 0x00020070;
    private const int ClsctxInprocServer = 1;

    private IMFMediaEngine engine;
    private IMFMediaEngineClassFactory factory;
    private IMFAttributes attributes;
    private MediaEngineNotify notify;
    private Form window;
    private Panel video;
    private Panel bottom;
    private TrackBar seek;
    private TrackBar volume;
    private Button playBtn;
    private Button muteBtn;
    private Label currentTime;
    private Label totalTime;
    private Label status;
    private Timer timer;

    private long durationTicks;
    private bool seeking;
    private bool muted;
    private bool fullscreen;
    private bool isPlaying = true;
    private bool engineReady;
    private bool initialPlayIssued;
    private bool comInitialized;
    private bool mfStarted;
    private bool shutdown;
    public static bool LastPlaybackStarted;
    public static string LastControlError;

    private FormBorderStyle previousBorder;
    private FormWindowState previousState;
    private Rectangle previousBounds;

    private const string PlayText = "\u25B6  PLAY";
    private const string PauseText = "\u2161  PAUSE";
    private const string StopText = "\u25A0  STOP";

    private void Check(int hr, string operation)
    {
        if (hr < 0)
            throw new COMException(operation + " failed: 0x" + hr.ToString("X8"), hr);
    }

    private Button MakeButton(string text, int width)
    {
        Button b = new Button();
        b.Text = text;
        b.Width = width;
        b.Height = 42;
        b.Margin = new Padding(4);
        b.FlatStyle = FlatStyle.Flat;
        b.FlatAppearance.BorderColor = Color.FromArgb(90, 90, 90);
        b.FlatAppearance.BorderSize = 1;
        b.BackColor = Color.FromArgb(55, 55, 55);
        b.ForeColor = Color.White;
        b.Font = new Font("Segoe UI", 10, FontStyle.Bold);
        b.Cursor = Cursors.Hand;
        b.TabStop = false;
        return b;
    }

    private static long SecondsToTicks(double seconds)
    {
        if (Double.IsNaN(seconds) || Double.IsInfinity(seconds) || seconds <= 0)
            return 0;
        double ticks = seconds * TimeSpan.TicksPerSecond;
        if (ticks >= Int64.MaxValue) return Int64.MaxValue;
        return (long)ticks;
    }

    private long ReadTime(bool readDuration)
    {
        if (engine == null) return 0;
        try
        {
            return SecondsToTicks(readDuration ? engine.GetDuration() : engine.GetCurrentTime());
        }
        catch { return 0; }
    }

    private void SetPosition(long ticks)
    {
        if (engine == null) return;
        if (durationTicks > 0) ticks = Math.Max(0, Math.Min(ticks, durationTicks));
        else ticks = Math.Max(0, ticks);
        Check(engine.SetCurrentTime(ticks / (double)TimeSpan.TicksPerSecond), "SetCurrentTime");
    }

    private string FormatTime(long ticks)
    {
        if (ticks < 0) ticks = 0;
        TimeSpan t = TimeSpan.FromTicks(ticks);
        if (t.TotalHours >= 1) return t.ToString(@"h\:mm\:ss");
        return t.ToString(@"mm\:ss");
    }

    private void Skip(long seconds)
    {
        if (engine == null) return;
        if (durationTicks <= 0) durationTicks = ReadTime(true);
        if (durationTicks <= 0)
        {
            status.Text = "Seeking unavailable: duration not ready";
            return;
        }
        long current = ReadTime(false);
        long target = current + seconds * TimeSpan.TicksPerSecond;
        SetPosition(target);
        currentTime.Text = FormatTime(Math.Max(0, Math.Min(target, durationTicks)));
    }

    private void RunControl(Action action)
    {
        try
        {
            action();
        }
        catch (Exception ex)
        {
            if (LastControlError == null)
                LastControlError = ex.ToString();
            if (status != null) status.Text = ex.Message;
        }
    }

    private void UpdateVideoFill()
    {
        if (engine == null || video == null ||
            video.ClientSize.Width <= 0 || video.ClientSize.Height <= 0)
            return;

        uint nativeWidth, nativeHeight;
        int sizeHr = engine.GetNativeVideoSize(out nativeWidth, out nativeHeight);
        if (sizeHr < 0 || nativeWidth == 0 || nativeHeight == 0)
            return;

        // Fill the panel without distorting the picture; crop only the excess.
        MFVideoNormalizedRect source = VideoFillMath.CalculateSourceRect(
            nativeWidth, nativeHeight,
            video.ClientSize.Width, video.ClientSize.Height);

        RECT destination = new RECT
        {
            left = 0,
            top = 0,
            right = video.ClientSize.Width,
            bottom = video.ClientSize.Height
        };

        IntPtr unknown = IntPtr.Zero;
        IntPtr mediaEngineEx = IntPtr.Zero;

        try
        {
            unknown = Marshal.GetIUnknownForObject(engine);
            Guid iid = IidMediaEngineEx;
            Check(Marshal.QueryInterface(unknown, ref iid, out mediaEngineEx),
                "QueryInterface(IMFMediaEngineEx)");

            IntPtr vtable = Marshal.ReadIntPtr(mediaEngineEx);
            IntPtr method = Marshal.ReadIntPtr(vtable, 47 * IntPtr.Size);
            UpdateVideoStreamDelegate update =
                (UpdateVideoStreamDelegate)Marshal.GetDelegateForFunctionPointer(
                    method, typeof(UpdateVideoStreamDelegate));

            Check(update(mediaEngineEx, ref source, ref destination, IntPtr.Zero),
                "IMFMediaEngineEx.UpdateVideoStream");
        }
        finally
        {
            if (mediaEngineEx != IntPtr.Zero) Marshal.Release(mediaEngineEx);
            if (unknown != IntPtr.Zero) Marshal.Release(unknown);
        }
    }

    private void TogglePlayback()
    {
        if (engine == null) return;
        if (isPlaying)
        {
            if (engineReady) Check(engine.Pause(), "Pause");
            isPlaying = false;
            playBtn.Text = PlayText;
            status.Text = "Paused";
        }
        else
        {
            isPlaying = true;
            playBtn.Text = PauseText;
            if (engineReady)
            {
                Check(engine.Play(), "Play");
                initialPlayIssued = true;
                status.Text = "Playing";
            }
            else status.Text = "Preparing playback...";
        }
    }

    private void StopPlayback()
    {
        if (engine == null) return;
        if (engineReady)
        {
            try { engine.Pause(); } catch { }
            try { engine.SetCurrentTime(0.0); } catch { }
        }
        isPlaying = false;
        playBtn.Text = PlayText;
        status.Text = "Stopped";
        currentTime.Text = "00:00";
        seek.Value = 0;
    }

    private void SeekFromSlider()
    {
        if (engine == null) return;
        if (durationTicks <= 0) durationTicks = ReadTime(true);
        if (durationTicks <= 0)
        {
            status.Text = "Seeking unavailable: duration not ready";
            return;
        }
        long target = (long)(durationTicks * (seek.Value / 1000.0));
        SetPosition(target);
        currentTime.Text = FormatTime(target);
    }

    private void ToggleFullscreen()
    {
        if (!fullscreen)
        {
            previousBorder = window.FormBorderStyle;
            previousState = window.WindowState;
            previousBounds = window.Bounds;
            if (bottom != null) bottom.Visible = false;
            window.FormBorderStyle = FormBorderStyle.None;
            window.WindowState = FormWindowState.Normal;
            window.Bounds = Screen.FromControl(window).Bounds;
            fullscreen = true;
        }
        else
        {
            // Restore while the form is Normal. Applying the saved border while
            // maximized can leave FormBorderStyle stuck at None on some systems.
            window.WindowState = FormWindowState.Normal;
            window.Bounds = previousBounds;
            window.FormBorderStyle = previousBorder;
            window.WindowState = previousState;
            fullscreen = false;
            if (bottom != null) bottom.Visible = true;
        }
        window.PerformLayout();
        video.Focus();
    }

    private void UpdateDuration()
    {
        if (durationTicks <= 0)
        {
            durationTicks = ReadTime(true);
            if (durationTicks > 0 && totalTime != null)
                totalTime.Text = FormatTime(durationTicks);
        }
    }

    private void RefreshPosition()
    {
        if (engine == null || shutdown) return;
        try
        {
            UpdateDuration();
            long position = ReadTime(false);
            if (!seeking && durationTicks > 0)
            {
                int value = (int)Math.Min(1000, Math.Max(0, position * 1000.0 / durationTicks));
                if (seek.Value != value) seek.Value = value;
            }
            currentTime.Text = FormatTime(position);
            if (engine.IsEnded() != 0)
            {
                isPlaying = false;
                playBtn.Text = PlayText;
                status.Text = "Finished";
            }
        }
        catch { }
    }

    public void PostMediaEvent(int eventCode, UIntPtr param1, int param2)
    {
        try
        {
            if (window == null || window.IsDisposed || !window.IsHandleCreated || shutdown) return;
            int p1 = unchecked((int)param1.ToUInt64());
            window.BeginInvoke(new Action<int, int, int>(HandleMediaEvent), eventCode, p1, param2);
        }
        catch { }
    }

    private void HandleMediaEvent(int eventCode, int param1, int param2)
    {
        if (shutdown || window == null || window.IsDisposed) return;
        try
        {
            switch (eventCode)
            {
                case 5: // ERROR
                    status.Text = "Playback error (engine " + param1.ToString() +
                        (param2 < 0 ? ", 0x" + param2.ToString("X8") : "") + ")";
                    break;
                case 7: // STALLED
                case 12: // WAITING
                case 1005: // BUFFERINGSTARTED
                    if (isPlaying) status.Text = "Buffering...";
                    break;
                case 10: // LOADEDMETADATA
                    UpdateDuration();
                    UpdateVideoFill();
                    break;
                case 11: // LOADEDDATA
                    UpdateDuration();
                    UpdateVideoFill();
                    break;
                case 14: // CANPLAY
                    engineReady = true;
                    UpdateDuration();
                    UpdateVideoFill();
                    if (isPlaying && engine != null && !initialPlayIssued)
                    {
                        Check(engine.Play(), "Play");
                        initialPlayIssued = true;
                        status.Text = "Playing";
                    }
                    break;
                case 13: // PLAYING
                    LastPlaybackStarted = true;
                    if (engine != null && engine.IsPaused() == 0)
                    {
                        isPlaying = true;
                        playBtn.Text = PauseText;
                        status.Text = "Playing";
                    }
                    break;
                case 9: // PAUSE
                    if (engine != null && engine.IsPaused() != 0)
                    {
                        isPlaying = false;
                        playBtn.Text = PlayText;
                        if (status.Text != "Stopped") status.Text = "Paused";
                    }
                    break;
                case 1006: // BUFFERINGENDED
                    if (isPlaying) status.Text = "Playing";
                    break;
                case 19: // ENDED
                    isPlaying = false;
                    playBtn.Text = PlayText;
                    status.Text = "Finished";
                    RefreshPosition();
                    break;
            }
        }
        catch (Exception ex)
        {
            if (status != null) status.Text = ex.Message;
        }
    }

    private void CreateMediaEngine(string path)
    {
        int hr = CoInitializeEx(IntPtr.Zero, 0);
        if (hr >= 0) comInitialized = true;
        else if (hr != unchecked((int)0x80010106)) Check(hr, "CoInitializeEx");

        Check(MFStartup(MfVersion, 0), "MFStartup");
        mfStarted = true;

        Guid classId = ClassIdMediaEngineFactory;
        Guid iid = IidMediaEngineFactory;
        Check(CoCreateInstance(ref classId, IntPtr.Zero, ClsctxInprocServer, ref iid, out factory),
            "CoCreateInstance(MFMediaEngineClassFactory)");
        Check(MFCreateAttributes(out attributes, 5), "MFCreateAttributes");

        notify = new MediaEngineNotify(this);
        Guid callbackKey = KeyMediaEngineCallback;
        Check(attributes.SetUnknown(ref callbackKey, notify), "SetUnknown(MF_MEDIA_ENGINE_CALLBACK)");
        ulong hwnd = unchecked((ulong)video.Handle.ToInt64());
        Guid playbackHwndKey = KeyMediaEnginePlaybackHwnd;
        Check(attributes.SetUINT64(ref playbackHwndKey, hwnd), "SetUINT64(MF_MEDIA_ENGINE_PLAYBACK_HWND)");
        Guid audioCategoryKey = KeyMediaEngineAudioCategory;
        Check(attributes.SetUINT32(ref audioCategoryKey, 1), "SetUINT32(MF_MEDIA_ENGINE_AUDIO_CATEGORY)"); // AudioCategory_Media
        Check(factory.CreateInstance(0, attributes, out engine), "IMFMediaEngineClassFactory.CreateInstance");
        Check(engine.SetAutoPlay(0), "SetAutoPlay");
        Check(engine.SetPreload(4), "SetPreload"); // MF_MEDIA_ENGINE_PRELOAD_AUTOMATIC
        Check(engine.SetVolume(volume.Value / 100.0), "SetVolume");
        if (muted) Check(engine.SetMuted(1), "SetMuted");

        string source = new Uri(Path.GetFullPath(path)).AbsoluteUri;
        Check(engine.SetSource(source), "SetSource");
        Check(engine.Load(), "Load");
    }

    private void ReleaseMediaEngine()
    {
        shutdown = true;
        if (notify != null) notify.Detach();
        if (engine != null)
        {
            try { engine.Shutdown(); } catch { }
            try { if (Marshal.IsComObject(engine)) Marshal.ReleaseComObject(engine); } catch { }
            engine = null;
        }
        if (attributes != null)
        {
            try { if (Marshal.IsComObject(attributes)) Marshal.ReleaseComObject(attributes); } catch { }
            attributes = null;
        }
        if (factory != null)
        {
            try { if (Marshal.IsComObject(factory)) Marshal.ReleaseComObject(factory); } catch { }
            factory = null;
        }
        notify = null;
        if (mfStarted)
        {
            try { MFShutdown(); } catch { }
            mfStarted = false;
        }
        if (comInitialized)
        {
            try { CoUninitialize(); } catch { }
            comInitialized = false;
        }
    }

    public void Run(string path)
    {
        Application.EnableVisualStyles();
        window = new Form();
        window.Text = Path.GetFileName(path);
        window.Width = 1100;
        window.Height = 740;
        window.MinimumSize = new Size(650, 450);
        window.StartPosition = FormStartPosition.CenterScreen;
        window.BackColor = Color.Black;
        window.KeyPreview = true;

        video = new Panel();
        video.Dock = DockStyle.Fill;
        video.BackColor = Color.Black;
        video.TabStop = true;

        video.SizeChanged += delegate
        {
            RunControl(delegate { UpdateVideoFill(); });
        };

        bottom = new Panel();
        bottom.Dock = DockStyle.Bottom;
        bottom.Height = 120;
        bottom.BackColor = Color.FromArgb(28, 28, 28);

        TableLayoutPanel seekRow = new TableLayoutPanel();
        seekRow.Dock = DockStyle.Top;
        seekRow.Height = 43;
        seekRow.ColumnCount = 3;
        seekRow.RowCount = 1;
        seekRow.Padding = new Padding(8, 0, 8, 0);
        seekRow.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 65));
        seekRow.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        seekRow.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 65));

        currentTime = new Label();
        currentTime.Name = "currentTime";
        currentTime.Text = "00:00";
        currentTime.ForeColor = Color.White;
        currentTime.TextAlign = ContentAlignment.MiddleCenter;
        currentTime.Dock = DockStyle.Fill;
        totalTime = new Label();
        totalTime.Name = "totalTime";
        totalTime.Text = "00:00";
        totalTime.ForeColor = Color.White;
        totalTime.TextAlign = ContentAlignment.MiddleCenter;
        totalTime.Dock = DockStyle.Fill;

        seek = new TrackBar();
        seek.Minimum = 0;
        seek.Maximum = 1000;
        seek.Value = 0;
        seek.TickStyle = TickStyle.None;
        seek.Dock = DockStyle.Fill;
        seek.Height = 38;
        seek.TabStop = false;
        seek.BackColor = Color.FromArgb(28, 28, 28);
        seekRow.Controls.Add(currentTime, 0, 0);
        seekRow.Controls.Add(seek, 1, 0);
        seekRow.Controls.Add(totalTime, 2, 0);

        FlowLayoutPanel controls = new FlowLayoutPanel();
        controls.Dock = DockStyle.Fill;
        controls.Padding = new Padding(10, 4, 10, 4);
        controls.WrapContents = false;
        controls.BackColor = Color.FromArgb(28, 28, 28);

        Button back = MakeButton("<< 10s", 85);
        playBtn = MakeButton(PauseText, 115);
        Button stop = MakeButton(StopText, 95);
        Button forward = MakeButton("10s >>", 85);
        muteBtn = MakeButton("MUTE", 85);
        Button full = MakeButton("FULLSCREEN", 125);
        playBtn.BackColor = Color.FromArgb(55, 85, 145);
        stop.BackColor = Color.FromArgb(145, 45, 45);

        Label volumeText = new Label();
        volumeText.Text = "VOLUME";
        volumeText.ForeColor = Color.White;
        volumeText.AutoSize = true;
        volumeText.Padding = new Padding(8, 14, 0, 0);
        volume = new TrackBar();
        volume.Minimum = 0;
        volume.Maximum = 100;
        volume.Value = 100;
        volume.TickFrequency = 20;
        volume.TickStyle = TickStyle.None;
        volume.Width = 110;
        volume.Height = 42;
        volume.TabStop = false;
        volume.BackColor = Color.FromArgb(28, 28, 28);

        status = new Label();
        status.Text = "Ready";
        status.ForeColor = Color.LightGray;
        status.AutoSize = true;
        status.Padding = new Padding(8, 14, 0, 0);
        controls.Controls.Add(back);
        controls.Controls.Add(playBtn);
        controls.Controls.Add(stop);
        controls.Controls.Add(forward);
        controls.Controls.Add(volumeText);
        controls.Controls.Add(volume);
        controls.Controls.Add(muteBtn);
        controls.Controls.Add(full);
        controls.Controls.Add(status);
        bottom.Controls.Add(controls);
        bottom.Controls.Add(seekRow);
        window.Controls.Add(video);
        window.Controls.Add(bottom);
        bottom.BringToFront();

        playBtn.Click += delegate { RunControl(delegate { TogglePlayback(); }); video.Focus(); };
        stop.Click += delegate { RunControl(delegate { StopPlayback(); }); video.Focus(); };
        back.Click += delegate { RunControl(delegate { Skip(-10); }); video.Focus(); };
        forward.Click += delegate { RunControl(delegate { Skip(10); }); video.Focus(); };
        muteBtn.Click += delegate
        {
            RunControl(delegate
            {
                if (engine == null) return;
                muted = !muted;
                Check(engine.SetMuted(muted ? 1 : 0), "SetMuted");
                muteBtn.Text = muted ? "UNMUTE" : "MUTE";
            });
            video.Focus();
        };
        full.Click += delegate { RunControl(delegate { ToggleFullscreen(); }); };
        volume.ValueChanged += delegate
        {
            RunControl(delegate
            {
                if (engine != null)
                {
                    Check(engine.SetVolume(volume.Value / 100.0), "SetVolume");
                    if (muted && volume.Value > 0)
                    {
                        muted = false;
                        Check(engine.SetMuted(0), "SetMuted");
                        muteBtn.Text = "MUTE";
                    }
                }
            });
        };
        volume.MouseUp += delegate { video.Focus(); };

        seek.MouseDown += delegate { seeking = true; };
        seek.Scroll += delegate
        {
            if (durationTicks <= 0) UpdateDuration();
            if (durationTicks > 0)
                currentTime.Text = FormatTime((long)(durationTicks * (seek.Value / 1000.0)));
        };
        seek.MouseUp += delegate
        {
            RunControl(delegate { SeekFromSlider(); });
            seeking = false;
            video.Focus();
        };

        window.KeyDown += delegate(object sender, KeyEventArgs e)
        {
            bool handled = true;
            if (e.KeyCode == Keys.Space) RunControl(delegate { TogglePlayback(); });
            else if (e.KeyCode == Keys.Left) RunControl(delegate { Skip(-10); });
            else if (e.KeyCode == Keys.Right) RunControl(delegate { Skip(10); });
            else if (e.KeyCode == Keys.F) RunControl(delegate { ToggleFullscreen(); });
            else if (e.KeyCode == Keys.M) 
			{
				RunControl(delegate
				{
					if (engine != null)
					{
						muted = !muted;
						Check(engine.SetMuted(muted ? 1 : 0), "SetMuted");
						muteBtn.Text = muted ? "UNMUTE" : "MUTE";
					}
				});
			}
            else if (e.KeyCode == Keys.Escape && fullscreen) RunControl(delegate { ToggleFullscreen(); });
            else if (e.KeyCode == Keys.Up) volume.Value = Math.Min(100, volume.Value + 5);
            else if (e.KeyCode == Keys.Down) volume.Value = Math.Max(0, volume.Value - 5);
            else handled = false;
            if (handled) { e.Handled = true; e.SuppressKeyPress = true; }
        };

        window.Shown += delegate
        {
            try
            {
                status.Text = "Opening media...";
                CreateMediaEngine(path);
                isPlaying = true;
                status.Text = "Preparing playback...";
                timer = new Timer();
                timer.Interval = 500;
                timer.Tick += delegate { RefreshPosition(); };
                timer.Start();
                video.Focus();
            }
            catch (Exception ex)
            {
                status.Text = "Playback error";
                MessageBox.Show(ex.Message, "Media Foundation Media Engine Error",
                    MessageBoxButtons.OK, MessageBoxIcon.Error);
                ReleaseMediaEngine();
            }
        };

        window.FormClosing += delegate
        {
            if (timer != null)
            {
                timer.Stop();
                timer.Dispose();
                timer = null;
            }
            ReleaseMediaEngine();
        };

        Application.Run(window);
    }

    public static void Start(string path)
    {
        LastPlaybackStarted = false;
        LastControlError = null;
        new NativeMfPlayer().Run(path);
    }
}



public static class WavFloatConverter {
    private static readonly byte[] IeeeFloatSubFormat = new byte[] {
        0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00,
        0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71
    };

    private static bool CopyFrom(string inputPath, long start, string outputPath) {
        bool created = false;
        try {
            using (FileStream input = new FileStream(inputPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
            using (FileStream output = new FileStream(outputPath, FileMode.CreateNew, FileAccess.Write, FileShare.None)) {
                created = true;
                input.Position = start;
                byte[] buf = new byte[65536];
                int n;
                while ((n = input.Read(buf, 0, buf.Length)) > 0) output.Write(buf, 0, n);
            }
            return true;
        } catch {
            if (created) { try { File.Delete(outputPath); } catch { } }
            return false;
        }
    }

    private static bool IsValidWavAt(FileStream fs, long offset) {
        long len = fs.Length;
        if (offset < 0 || offset + 12 > len) return false;
        byte[] h = new byte[12];
        fs.Position = offset;
        if (fs.Read(h, 0, 12) != 12) return false;
        if (Encoding.ASCII.GetString(h, 0, 4) != "RIFF" || Encoding.ASCII.GetString(h, 8, 4) != "WAVE") return false;
        long end = offset + 8L + BitConverter.ToUInt32(h, 4);
        if (end > len || end <= offset + 12) return false;
        long pos = offset + 12;
        bool hasFmt = false, hasData = false;
        byte[] ch = new byte[8];
        while (pos + 8 <= end) {
            fs.Position = pos;
            if (fs.Read(ch, 0, 8) != 8) return false;
            string id = Encoding.ASCII.GetString(ch, 0, 4);
            long size = BitConverter.ToUInt32(ch, 4);
            long next = pos + 8 + size + (size & 1L);
            if (pos + 8 + size > end || next > end) return false;
            if (id == "fmt ") { if (size < 16) return false; hasFmt = true; }
            else if (id == "data") { if (size <= 0) return false; hasData = true; }
            pos = next;
        }
        return pos == end && hasFmt && hasData;
    }

    // Offset of a valid RIFF/WAVE container, or 0 when the file starts with RIFF already.
    private static long FindWavStart(string path) {
        using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite)) {
            long length = fs.Length;
            byte[] head = new byte[12];
            fs.Position = 0;
            int got = fs.Read(head, 0, 12);
            if (got == 12 && head[0] == 0x52 && head[1] == 0x49 && head[2] == 0x46 && head[3] == 0x46) return 0;
            const int Chunk = 65536;
            byte[] buf = new byte[Chunk];
            long pos = 0;
            while (pos < length) {
                fs.Position = pos;
                int read = 0;
                while (read < Chunk) { int c = fs.Read(buf, read, Chunk - read); if (c <= 0) break; read += c; }
                if (read < 12) break;
                for (int i = 0; i + 12 <= read; i++) {
                    if (buf[i] == 0x52 && buf[i + 1] == 0x49 && buf[i + 2] == 0x46 && buf[i + 3] == 0x46 &&
                        buf[i + 8] == 0x57 && buf[i + 9] == 0x41 && buf[i + 10] == 0x56 && buf[i + 11] == 0x45) {
                        if (IsValidWavAt(fs, pos + i)) return pos + i;
                    }
                }
                if (pos + read >= length) break;
                pos += read - 11;
            }
        }
        return 0;
    }

    private static readonly int[][] Mp3Rates = new int[][] {
        new int[] { 32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448 },
        new int[] { 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384 },
        new int[] { 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320 },
        new int[] { 32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256 },
        new int[] { 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160 }
    };

    // Frame length (>0) of the MPEG audio header at p, or 0 if it is not a valid header.
    private static int MpegFrame(byte[] b, int p, out int ver, out int layer, out int rate) {
        ver = 0; layer = 0; rate = 0;
        if (p < 0 || p + 4 > b.Length) return 0;
        if (b[p] != 0xFF || (b[p + 1] & 0xE0) != 0xE0) return 0;
        int verBits = (b[p + 1] >> 3) & 3;
        int layerBits = (b[p + 1] >> 1) & 3;
        int br = (b[p + 2] >> 4) & 15;
        int sr = (b[p + 2] >> 2) & 3;
        int pad = (b[p + 2] >> 1) & 1;
        if (verBits == 1 || layerBits == 0 || br == 0 || br == 15 || sr == 3) return 0;
        bool mpeg1 = verBits == 3;
        int table;
        if (layerBits == 3) table = mpeg1 ? 0 : 3;
        else if (layerBits == 2) table = mpeg1 ? 1 : 4;
        else table = mpeg1 ? 2 : 4;
        int bitrate = Mp3Rates[table][br - 1] * 1000;
        int[] rates = verBits == 3 ? new int[] { 44100, 48000, 32000 }
                    : verBits == 2 ? new int[] { 22050, 24000, 16000 }
                    : new int[] { 11025, 12000, 8000 };
        int sampleRate = rates[sr];
        int len;
        if (layerBits == 3) len = (12 * bitrate / sampleRate + pad) * 4;
        else { int coef = (layerBits == 1 && !mpeg1) ? 72 : 144; len = coef * bitrate / sampleRate + pad; }
        if (len < 4) return 0;
        ver = verBits; layer = layerBits; rate = sampleRate;
        return len;
    }

    private static long Id3End(FileStream fs) {
        long len = fs.Length, off = 0;
        byte[] h = new byte[10];
        while (off + 10 <= len) {
            fs.Position = off;
            if (fs.Read(h, 0, 10) != 10) break;
            if (h[0] != 0x49 || h[1] != 0x44 || h[2] != 0x33) break;
            if (h[3] < 2 || h[3] > 4) break;
            if (((h[6] | h[7] | h[8] | h[9]) & 0x80) != 0) break;
            long size = ((long)h[6] << 21) | ((long)h[7] << 14) | ((long)h[8] << 7) | (long)h[9];
            long end = off + 10 + size + ((h[3] == 4 && (h[5] & 0x10) != 0) ? 10 : 0);
            if (end > len || end <= off) break;
            off = end;
        }
        return off;
    }

    
    
    private static long FindMp3JunkStart(string path) {
        using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite)) {
            long length = fs.Length;
            long id3 = Id3End(fs);
            if (id3 >= length) return 0;
            const int Chunk = 262144;
            const int Overlap = 8192;
            byte[] buf = new byte[Chunk];
            long pos = id3;
            while (pos < length) {
                fs.Position = pos;
                int read = 0;
                while (read < Chunk) { int c = fs.Read(buf, read, Chunk - read); if (c <= 0) break; read += c; }
                if (read < 4) break;
                bool last = pos + read >= length;
                int lastCand = last ? read - 4 : read - Overlap - 1;
                for (int i = 0; i <= lastCand; i++) {
                    if (buf[i] != 0xFF) continue;
                    int v1, l1, r1, v2, l2, r2, v3, l3, r3;
                    int n1 = MpegFrame(buf, i, out v1, out l1, out r1);
                    if (n1 == 0) continue;
                    int n2 = MpegFrame(buf, i + n1, out v2, out l2, out r2);
                    if (n2 == 0 || v2 != v1 || l2 != l1 || r2 != r1) continue;
                    int n3 = MpegFrame(buf, i + n1 + n2, out v3, out l3, out r3);
                    if (n3 == 0 || v3 != v1 || l3 != l1 || r3 != r1) continue;
                    long found = pos + i;
                    return found == id3 ? 0 : found;
                }
                if (last) break;
                int adv = read - Overlap;
                if (adv <= 0) break;
                pos += adv;
            }
        }
        return 0;
    }

    // Writes a fixed temporary copy and returns true when the file needs one:
    // IEEE-float WAV -> PCM16, or leading junk bytes before WAV/MP3 data.
    // Returns false when the original can be played as-is. Originals are never modified.
    public static bool TryPrepare(string inputPath, string outputPath, bool isWav) {
        try {
            if (isWav) {
                //if (TryConvertFile(inputPath, outputPath)) return true;
                long start = FindWavStart(inputPath);
                if (start > 0) return CopyFrom(inputPath, start, outputPath);
                return false;
            }
            long mp3 = FindMp3JunkStart(inputPath);
            if (mp3 > 0) return CopyFrom(inputPath, mp3, outputPath);
            return false;
        } catch {
            return false;
        }
    }

    // Entry point: converts when the file (or a RIFF/WAVE container hidden behind
    // leading junk bytes) is IEEE-float. Ordinary PCM files return false quickly,
    // because a valid RIFF/WAVE header at offset 0 is never scanned past.
    

    // Decodes IEEE-float WAV data directly to signed 16-bit PCM in memory.
    // Returns false for non-float WAVs or layouts not handled by waveOut.
    public static bool TryDecodeToPcm(string inputPath, out byte[] pcm, out int channels, out int sampleRate) {
        pcm = null; channels = 0; sampleRate = 0;
        try {
            long startOffset = FindWavStart(inputPath);
            using (FileStream input = new FileStream(inputPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
            using (BinaryReader reader = new BinaryReader(input)) {
                if (startOffset < 0 || startOffset + 12 > input.Length) return false;
                input.Position = startOffset;
                byte[] riff = reader.ReadBytes(12);
                if (riff.Length != 12 || Encoding.ASCII.GetString(riff, 0, 4) != "RIFF" ||
                    Encoding.ASCII.GetString(riff, 8, 4) != "WAVE") return false;

                long containerEnd = startOffset + 8L + BitConverter.ToUInt32(riff, 4);
                if (containerEnd > input.Length || containerEnd < startOffset + 12) return false;

                byte[] format = null;
                long dataOffset = -1, dataSize = -1;
                long position = startOffset + 12;
                while (position + 8 <= containerEnd) {
                    input.Position = position;
                    byte[] chunkHeader = reader.ReadBytes(8);
                    if (chunkHeader.Length != 8) return false;
                    string chunkId = Encoding.ASCII.GetString(chunkHeader, 0, 4);
                    long chunkSize = BitConverter.ToUInt32(chunkHeader, 4);
                    long chunkData = position + 8;
                    long chunkEnd = chunkData + chunkSize;
                    long nextChunk = chunkEnd + (chunkSize & 1L);
                    if (chunkEnd > containerEnd || nextChunk > containerEnd) return false;

                    if (chunkId == "fmt " && format == null) {
                        if (chunkSize < 16) return false;
                        input.Position = chunkData;
                        format = reader.ReadBytes((int)Math.Min(chunkSize, 40L));
                        if (format.Length < 16) return false;
                    } else if (chunkId == "data" && dataOffset < 0) {
                        dataOffset = chunkData;
                        dataSize = chunkSize;
                    }
                    position = nextChunk;
                }

                if (position != containerEnd || format == null || dataOffset < 0 || dataSize <= 0) return false;

                ushort formatTag = BitConverter.ToUInt16(format, 0);
                int ch = BitConverter.ToUInt16(format, 2);
                uint hz = BitConverter.ToUInt32(format, 4);
                uint byteRate = BitConverter.ToUInt32(format, 8);
                ushort blockAlign = BitConverter.ToUInt16(format, 12);
                ushort bits = BitConverter.ToUInt16(format, 14);
                bool isFloat = formatTag == 3;

                if (formatTag == 0xFFFE) {
                    if (format.Length < 40 || BitConverter.ToUInt16(format, 16) < 22 ||
                        BitConverter.ToUInt16(format, 18) != bits) return false;
                    isFloat = true;
                    for (int i = 0; i < 16; i++) {
                        if (format[24 + i] != IeeeFloatSubFormat[i]) { isFloat = false; break; }
                    }
                }
                if (!isFloat || ch < 1 || ch > 2 || hz < 1 || hz > 768000 ||
                    (bits != 32 && bits != 64)) return false;

                int bytesPerSample = bits / 8;
                int expectedBlockAlign = ch * bytesPerSample;
                if (blockAlign != expectedBlockAlign || dataSize % blockAlign != 0 ||
                    byteRate != (long)hz * blockAlign) return false;

                long outputLength = (dataSize / bytesPerSample) * 2L;
                if (outputLength <= 0 || outputLength > Int32.MaxValue) return false;
                byte[] converted = new byte[(int)outputLength];
                byte[] buffer = new byte[65536 - (65536 % bytesPerSample)];
                input.Position = dataOffset;
                long remaining = dataSize;
                int outputOffset = 0;

                while (remaining > 0) {
                    int wanted = (int)Math.Min(buffer.Length, remaining);
                    wanted -= wanted % bytesPerSample;
                    if (wanted <= 0) return false;
                    int read = 0;
                    while (read < wanted) {
                        int count = input.Read(buffer, read, wanted - read);
                        if (count <= 0) return false;
                        read += count;
                    }

                    for (int i = 0; i < read; i += bytesPerSample) {
                        double sample = bits == 32
                            ? (double)BitConverter.ToSingle(buffer, i)
                            : BitConverter.ToDouble(buffer, i);
                        short pcmSample;
                        if (Double.IsNaN(sample) || Double.IsInfinity(sample)) pcmSample = 0;
                        else if (sample >= 1.0) pcmSample = Int16.MaxValue;
                        else if (sample <= -1.0) pcmSample = Int16.MinValue;
                        else pcmSample = (short)Math.Round(sample < 0 ? sample * 32768.0 : sample * 32767.0);
                        ushort sampleBits = unchecked((ushort)pcmSample);
                        converted[outputOffset++] = (byte)(sampleBits & 0xFF);
                        converted[outputOffset++] = (byte)(sampleBits >> 8);
                    }
                    remaining -= read;
                }

                pcm = converted;
                channels = ch;
                sampleRate = (int)hz;
                return true;
            }
        } catch {
            pcm = null; channels = 0; sampleRate = 0;
            return false;
        }
    }
	
}

internal static class BinaryRead
{
    internal static string Tag(byte[] b, int o)
    {
        return Encoding.ASCII.GetString(b, o, 4);
    }

    internal static uint BE32(byte[] b, int o)
    {
        return ((uint)b[o] << 24) | ((uint)b[o + 1] << 16) |
               ((uint)b[o + 2] << 8) | b[o + 3];
    }

    internal static int BE16(byte[] b, int o)
    {
        return (b[o] << 8) | b[o + 1];
    }
}

// Remuxes AAC stored in a CAF ('aac ', 'aach', 'aacp') into an ADTS stream that Media Foundation can play.
// No audio is re-encoded: each CAF packet becomes one ADTS frame. Encoder priming/remainder trimming is not applied.
internal static class CafAacDemux
{
    private static readonly int[] AacRates = { 96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350 };

    private static byte[] ReadAt(FileStream fs, long offset, int count)
    {
        byte[] b = new byte[count];
        fs.Position = offset;
        int got = 0;
        while (got < count)
        {
            int r = fs.Read(b, got, count - got);
            if (r <= 0) throw new EndOfStreamException();
            got += r;
        }
        return b;
    }

    private static long BE64(byte[] b, int o)
    {
        ulong v = 0;
        for (int i = 0; i < 8; i++) v = (v << 8) | b[o + i];
        return unchecked((long)v);
    }

    private static bool IsAacTag(string t)
    {
        return t == "aac " || t == "aach" || t == "aacp";
    }

    public static bool IsCafAac(string path)
    {
        try
        {
            using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
            {
                if (fs.Length < 8 + 12 + 32) return false;
                byte[] h = ReadAt(fs, 0, 8 + 12 + 32);
                if (BinaryRead.Tag(h, 0) != "caff" || BinaryRead.Tag(h, 8) != "desc") return false;
                return IsAacTag(BinaryRead.Tag(h, 8 + 12 + 8));
            }
        }
        catch { return false; }
    }

    private static int ReadDescLen(byte[] d, ref int p)
    {
        int len = 0;
        for (int i = 0; i < 4; i++)
        {
            if (p >= d.Length) return -1;
            byte b = d[p++];
            len = (len << 7) | (b & 0x7F);
            if ((b & 0x80) == 0) return len;
        }
        return -1;
    }

    // The CAF magic cookie is an MPEG-4 ES_Descriptor (optionally inside an 'esds' atom); the
    // AudioSpecificConfig is the DecoderSpecificInfo (tag 0x05) inside it. A bare ASC is also accepted.
    private static byte[] FindAsc(byte[] k)
    {
        int p = 0;
        if (k.Length >= 12 && BinaryRead.Tag(k, 4) == "esds") p = 12;
        if (p < k.Length && k[p] == 0x03)
        {
            p++;
            if (ReadDescLen(k, ref p) < 0) return null;
            p += 2;
            if (p >= k.Length) return null;
            int fl = k[p++];
            if ((fl & 0x80) != 0) p += 2;
            if ((fl & 0x40) != 0) { if (p >= k.Length) return null; p += 1 + k[p]; }
            if ((fl & 0x20) != 0) p += 2;
            if (p >= k.Length || k[p] != 0x04) return null;
            p++;
            if (ReadDescLen(k, ref p) < 0) return null;
            p += 13;
            if (p >= k.Length || k[p] != 0x05) return null;
            p++;
            int l = ReadDescLen(k, ref p);
            if (l < 2 || p + l > k.Length) return null;
            byte[] asc = new byte[l];
            Array.Copy(k, p, asc, 0, l);
            return asc;
        }
        if (k.Length >= 2 && k.Length <= 16) return (byte[])k.Clone();
        return null;
    }

    private static int GetBits(byte[] d, ref int pos, int n)
    {
        int v = 0;
        for (int i = 0; i < n; i++)
        {
            int byteIdx = pos >> 3;
            if (byteIdx >= d.Length) throw new EndOfStreamException();
            v = (v << 1) | ((d[byteIdx] >> (7 - (pos & 7))) & 1);
            pos++;
        }
        return v;
    }

    private static string ParseAsc(byte[] asc, double descRate, out int profile, out int freqIdx, out int chanCfg)
    {
        profile = 0; freqIdx = 0; chanCfg = 0;
        try
        {
            int pos = 0;
            int aot = GetBits(asc, ref pos, 5);
            if (aot == 31) aot = 32 + GetBits(asc, ref pos, 6);
            int fi = GetBits(asc, ref pos, 4);
            if (fi == 15)
            {
                int rate = GetBits(asc, ref pos, 24);
                fi = Array.IndexOf(AacRates, rate);
            }
            int cc = GetBits(asc, ref pos, 4);
            if (aot == 5 || aot == 29)
            {
                // Explicit HE-AAC signalling: extension rate, then the real (core) object type.
                int efi = GetBits(asc, ref pos, 4);
                if (efi == 15) GetBits(asc, ref pos, 24);
                aot = GetBits(asc, ref pos, 5);
                if (aot == 31) aot = 32 + GetBits(asc, ref pos, 6);
            }
            if (fi < 0 || fi > 12) fi = Array.IndexOf(AacRates, (int)Math.Round(descRate));
            if (fi < 0 || fi > 12) return "CAF AAC: unsupported sample rate";
            if (aot < 1 || aot > 4) return "CAF AAC: unsupported AAC object type " + aot;
            if (cc < 1 || cc > 7) return "CAF AAC: unsupported channel configuration " + cc;
            profile = aot - 1; freqIdx = fi; chanCfg = cc;
            return null;
        }
        catch (EndOfStreamException) { return "CAF AAC: truncated AudioSpecificConfig"; }
    }

    // Returns null on success, otherwise an error message. outPath is only left behind on success.
    public static string ExtractAdts(string path, string outPath)
    {
        try
        {
            using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
            {
                long len = fs.Length;
                if (len < 8 + 12 + 32) return "CAF AAC: file is too short";
                byte[] hd = ReadAt(fs, 0, 8);
                if (BinaryRead.Tag(hd, 0) != "caff" || BinaryRead.BE16(hd, 4) != 1) return "CAF AAC: not a CAF file";

                double rate = 0; string fmt = null; uint bpp = 0;
                long kukiOff = -1, kukiSize = 0, paktOff = -1, paktSize = 0, dataOff = -1, dataSize = 0;
                long pos = 8;
                while (pos + 12 <= len)
                {
                    byte[] ch = ReadAt(fs, pos, 12);
                    string type = BinaryRead.Tag(ch, 0);
                    long size = BE64(ch, 4);
                    long body = pos + 12;
					if (size < -1)
					{
						return "CAF AAC: invalid chunk size";
					}
					if (size == -1)
					{
						if (type != "data")
							return "CAF AAC: unexpected unknown-size chunk";
						size = len - body;
					}
                    if (size > len - body) return "CAF AAC: truncated chunk";
                    if (type == "desc")
                    {
                        if (size < 32) return "CAF AAC: description chunk is too short";
                        byte[] d = ReadAt(fs, body, 32);
                        byte[] rb = new byte[8];
                        for (int i = 0; i < 8; i++) rb[i] = d[7 - i];
                        rate = BitConverter.ToDouble(rb, 0);
                        fmt = BinaryRead.Tag(d, 8);
                        bpp = BinaryRead.BE32(d, 16);
                    }
                    else if (type == "kuki") { kukiOff = body; kukiSize = size; }
                    else if (type == "pakt") { paktOff = body; paktSize = size; }
                    else if (type == "data") { dataOff = body; dataSize = size; }
                    pos = body + size;
                }
                if (fmt == null || !IsAacTag(fmt)) return "CAF AAC: not an AAC CAF";
                if (kukiOff < 0 || kukiSize < 2 || kukiSize > 4096) return "CAF AAC: missing codec configuration";
                if (dataOff < 0 || dataSize < 5) return "CAF AAC: missing audio data";

                int profile, freqIdx, chanCfg;
                byte[] asc = FindAsc(ReadAt(fs, kukiOff, (int)kukiSize));
                if (asc == null) return "CAF AAC: unreadable codec configuration";
                string ascError = ParseAsc(asc, rate, out profile, out freqIdx, out chanCfg);
                if (ascError != null) return ascError;

                // Packet sizes.
                long audioStart = dataOff + 4;            // 4-byte edit count precedes the packets
                long audioSize = dataSize - 4;
                System.Collections.Generic.List<int> sizes = new System.Collections.Generic.List<int>();
                if (bpp != 0)
                {	
					if (bpp > 8184u) return "CAF AAC: packet size exceeds ADTS limit";
					if (audioSize % bpp != 0) return "CAF AAC: audio data ends with a partial packet";
                    if (audioSize / bpp > 10000000L) return "CAF AAC: too many packets";
                    for (long i = 0; i < audioSize / bpp; i++) sizes.Add((int)bpp);
                }
                else
                {
                    if (paktOff < 0 || paktSize < 24) return "CAF AAC: missing packet table";
                    long packets = BE64(ReadAt(fs, paktOff, 8), 0);
                    if (packets <= 0 || packets > 10000000L) return "CAF AAC: invalid packet count";
                    byte[] pt = ReadAt(fs, paktOff + 24, (int)(paktSize - 24));
                    int q = 0;
                    for (long i = 0; i < packets; i++)
                    {
                        long v = 0; int n = 0; bool done = false;
                        while (q < pt.Length && n < 5)
                        {
                            byte b = pt[q++]; n++;
                            v = (v << 7) | (uint)(b & 0x7F);
                            if ((b & 0x80) == 0) { done = true; break; }
                        }
                        if (!done || v < 1 || v > 8184) return "CAF AAC: invalid packet size";
                        sizes.Add((int)v);
                    }
                }
                long total = 0;
                for (int i = 0; i < sizes.Count; i++) total += sizes[i];
                if (sizes.Count == 0 || total > audioSize) return "CAF AAC: packet table does not fit the audio data";

                bool ok = false;
                try
                {
                    using (FileStream o = new FileStream(outPath, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                    {
                        byte[] hdr = new byte[7];
                        long off = audioStart;
                        for (int i = 0; i < sizes.Count; i++)
                        {
                            int sz = sizes[i];
                            int fl = sz + 7;
                            hdr[0] = 0xFF;
                            hdr[1] = 0xF1;                                                   // MPEG-4, layer 0, no CRC
                            hdr[2] = (byte)((profile << 6) | (freqIdx << 2) | (chanCfg >> 2));
                            hdr[3] = (byte)(((chanCfg & 3) << 6) | (fl >> 11));
                            hdr[4] = (byte)((fl >> 3) & 0xFF);
                            hdr[5] = (byte)(((fl & 7) << 5) | 0x1F);
                            hdr[6] = 0xFC;
                            o.Write(hdr, 0, 7);
                            byte[] pk = ReadAt(fs, off, sz);
                            o.Write(pk, 0, sz);
                            off += sz;
                        }
                    }
                    ok = true;
                }
                finally
                {
                    if (!ok) { try { File.Delete(outPath); } catch { } }
                }
                return null;
            }
        }
        catch (EndOfStreamException) { return "CAF AAC: truncated file"; }
        catch (IOException ex) { return "CAF AAC: " + ex.Message; }
    }
}

internal static class CafPcmDecoder
{
    private const uint FloatFlag = 1u;
    private const uint LittleEndianFlag = 2u;
    private const uint SignedFlag = 4u;
    private const uint PackedFlag = 8u;
    private const uint AlignedHighFlag = 16u;
    private const uint NonInterleavedFlag = 32u;

    
    
    private static long BE64Signed(byte[] b, int o)
    {
        ulong v = ((ulong)b[o] << 56) | ((ulong)b[o + 1] << 48) |
                  ((ulong)b[o + 2] << 40) | ((ulong)b[o + 3] << 32) |
                  ((ulong)b[o + 4] << 24) | ((ulong)b[o + 5] << 16) |
                  ((ulong)b[o + 6] << 8) | b[o + 7];
        return unchecked((long)v);
    }

    private static byte[] ReadExact(FileStream fs, long offset, int count)
    {
        if (offset < 0 || count < 0 || offset > fs.Length || count > fs.Length - offset)
            throw new EndOfStreamException("CAF chunk is outside the file");
        byte[] b = new byte[count];
        fs.Position = offset;
        int got = 0;
        while (got < count)
        {
            int n = fs.Read(b, got, count - got);
            if (n <= 0) throw new EndOfStreamException("CAF chunk is truncated");
            got += n;
        }
        return b;
    }

    private static double ReadBEFloat64(byte[] b, int o)
    {
        byte[] v = new byte[8];
        for (int i = 0; i < 8; i++) v[i] = b[o + 7 - i];
        return BitConverter.ToDouble(v, 0);
    }

    private static int DefaultChannelMask(int ch)
    {
        switch (ch)
        {
            case 1: return 0x4;    // front center
            case 2: return 0x3;    // front left/right
            case 3: return 0x7;    // front left/right/center
            case 4: return 0x33;   // front left/right + back left/right
            case 5: return 0x37;   // front left/right/center + back left/right
            case 6: return 0x3F;   // 5.1
            case 7: return 0x13F;  // 6.1
            case 8: return 0x63F;  // 7.1
            default: return 0;
        }
    }

    private static double ReadSample(byte[] raw, int o, int bytes, int bits,
                                    bool isFloat, bool isSigned, bool little, bool alignedHigh)
    {
        if (isFloat)
        {
            if (bits == 32)
            {
                uint u = 0;
                if (little)
                {
                    for (int i = 3; i >= 0; i--) u = (u << 8) | raw[o + i];
                }
                else
                {
                    for (int i = 0; i < 4; i++) u = (u << 8) | raw[o + i];
                }
                byte[] fb = BitConverter.GetBytes(u);
                return BitConverter.ToSingle(fb, 0);
            }
            if (bits == 64)
            {
                ulong u = 0;
                if (little)
                {
                    for (int i = 7; i >= 0; i--) u = (u << 8) | raw[o + i];
                }
                else
                {
                    for (int i = 0; i < 8; i++) u = (u << 8) | raw[o + i];
                }
                byte[] db = BitConverter.GetBytes(u);
                return BitConverter.ToDouble(db, 0);
            }
            throw new InvalidDataException("CAF LPCM float must be 32- or 64-bit");
        }

        ulong v = 0;
        if (little)
        {
            for (int i = bytes - 1; i >= 0; i--) v = (v << 8) | raw[o + i];
        }
        else
        {
            for (int i = 0; i < bytes; i++) v = (v << 8) | raw[o + i];
        }

        int shift = bytes * 8 - bits;
        if (alignedHigh && shift > 0) v >>= shift;

        if (bits == 8)
        {
            if (isSigned) return unchecked((sbyte)(byte)v) / 128.0;
            return ((int)(byte)v - 128) / 128.0;
        }
        ulong sign = 1UL << (bits - 1);
        if (isSigned)
        {
            long sv = (v & sign) != 0
                ? unchecked((long)(v | (~0UL << bits)))
                : (long)v;
            return sv / (double)sign;
        }
        return ((double)v - sign) / sign;
    }

	private static int[] IdentityOrder(int channels)
	{
		int[] o = new int[channels];
		for (int i = 0; i < channels; i++) o[i] = i;
		return o;
	}

	private static int PopCount(int v)
	{
		int n = 0;
		uint u = unchecked((uint)v);
		while (u != 0) { u &= u - 1; n++; }
		return n;
	}

	// Windows SPEAKER_* bit for one CAF channel label, or -1 when unsupported.
	private static int CafLabelToWindowsSpeakerBit(uint label)
	{
		switch (label)
		{
			case 1:  return 0x00001; // Left
			case 2:  return 0x00002; // Right
			case 3:  return 0x00004; // Center
			case 4:  return 0x00008; // LFE
			case 5:  return 0x00010; // Left surround
			case 6:  return 0x00020; // Right surround
			case 7:  return 0x00040; // Left center
			case 8:  return 0x00080; // Right center
			case 9:  return 0x00100; // Center surround
			case 10: return 0x00200; // Left surround direct
			case 11: return 0x00400; // Right surround direct
			case 12: return 0x00800; // Top center surround
			case 13: return 0x01000; // Vertical height left
			case 14: return 0x02000; // Vertical height center
			case 15: return 0x04000; // Vertical height right
			case 16: return 0x08000; // Top back left
			case 17: return 0x10000; // Top back center
			case 18: return 0x20000; // Top back right
			case 33: return 0x00010; // Rear surround left
			case 34: return 0x00020; // Rear surround right
			case 44: return 0x00100; // Center surround direct
			default: return -1;
		}
	}

	// CAF/Core Audio channel-bitmap bits 0..17 are numerically identical to the Windows SPEAKER_* bits,
	// and the channels in the data are stored in ascending bit order, so no reordering is needed.
	private static int ConvertCafBitmapToWindowsMask(uint bitmap, int channels, int fallbackMask)
	{
		if ((bitmap & 0xFFFC0000u) != 0) return fallbackMask;
		int mask = unchecked((int)bitmap);
		return PopCount(mask) == channels ? mask : fallbackMask;
	}

	// Speaker bits in FILE channel order for the Core Audio layout tags whose channel order is unambiguous.
	// MPEG 3.0 A/B (113/114) are deliberately omitted because Apple's ALAC headers and Core Audio disagree
	// about which of the two is "C L R"; they fall back to the default order.
	private static int[] CafLayoutTagSpeakerBits(int layoutId, int channels)
	{
		const int L = 0x1, R = 0x2, C = 0x4, LFE = 0x8, Ls = 0x10, Rs = 0x20, Lc = 0x40, Rc = 0x80, Cs = 0x100;
		int[] bits;
		switch (layoutId)
		{
			case 100: bits = new int[] { C }; break;                              // Mono
			case 101: case 102: case 103: case 106:
				bits = new int[] { L, R }; break;                                // Stereo variants
			case 108: bits = new int[] { L, R, Ls, Rs }; break;                   // Quadraphonic
			case 116: bits = new int[] { C, L, R, Cs }; break;                    // MPEG 4.0 B
			case 117: bits = new int[] { L, R, C, Ls, Rs }; break;                // MPEG 5.0 A
			case 120: bits = new int[] { C, L, R, Ls, Rs }; break;                // MPEG 5.0 D
			case 121: bits = new int[] { L, R, C, LFE, Ls, Rs }; break;           // MPEG 5.1 A
			case 124: bits = new int[] { C, L, R, Ls, Rs, LFE }; break;           // MPEG 5.1 D
			case 126: bits = new int[] { L, R, C, LFE, Ls, Rs, Lc, Rc }; break;   // MPEG 7.1 A
			case 127: bits = new int[] { C, Lc, Rc, L, R, Ls, Rs, LFE }; break;   // MPEG 7.1 B
			case 142: bits = new int[] { C, L, R, Ls, Rs, Cs, LFE }; break;       // AAC 6.1
			default: return null;
		}
		return bits.Length == channels ? bits : null;
	}

	//private static int CafLayoutTagToWindowsMask(int layoutId, int channels, int fallbackMask)
	//{
	//	int[] bits = CafLayoutTagSpeakerBits(layoutId, channels);
	//	if (bits == null) return fallbackMask;
	//	int mask = 0;
	//	for (int i = 0; i < bits.Length; i++) mask |= bits[i];
	//	return PopCount(mask) == channels ? mask : fallbackMask;
	//}

	// Resolves a CAF 'chan' chunk to a Windows channel mask plus a source-channel order.
	// order[outputIndex] = index of the channel in the file. Windows expects channel data in ascending
	// speaker-bit order, so channels stored in another order are reordered. Any unusable or inconsistent
	// layout falls back to the default mask and the file order.
	private static int ChannelLayoutFromChan(byte[] raw, int channels, int fallbackMask, out int[] order)
	{
		order = IdentityOrder(channels);
		if (raw == null || raw.Length < 12) return fallbackMask;

		uint tag = BinaryRead.BE32(raw, 0);
		uint bitmap = BinaryRead.BE32(raw, 4);
		uint descriptions = BinaryRead.BE32(raw, 8);

		const uint UseBitmap = 0x00010000;   // kCAFChannelLayoutTag_UseChannelBitmap
		const uint UseDescriptions = 0;      // kCAFChannelLayoutTag_UseChannelDescriptions

		if (tag == UseBitmap)
			return ConvertCafBitmapToWindowsMask(bitmap, channels, fallbackMask);

		int[] bits;
		if (tag == UseDescriptions)
		{
			if (descriptions != (uint)channels) return fallbackMask;
			if (12L + (long)descriptions * 20L > raw.Length) return fallbackMask;
			bits = new int[channels];
			for (int i = 0; i < channels; i++)
			{
				int bit = CafLabelToWindowsSpeakerBit(BinaryRead.BE32(raw, 12 + i * 20));
				if (bit < 0) return fallbackMask;
				bits[i] = bit;
			}
		}
		else
		{
			int layoutId = (int)(tag >> 16);
			int tagChannels = (int)(tag & 0xFFFF);
			if (tagChannels != channels) return fallbackMask;
			bits = CafLayoutTagSpeakerBits(layoutId, channels);
			if (bits == null) return fallbackMask;
		}

		int mask = 0;
		for (int i = 0; i < bits.Length; i++)
		{
			if ((mask & bits[i]) != 0) return fallbackMask;   // duplicate speaker
			mask |= bits[i];
		}
		if (PopCount(mask) != channels) return fallbackMask;

		int[] keys = (int[])bits.Clone();
		int[] idx = IdentityOrder(channels);
		Array.Sort(keys, idx);
		order = idx;
		return mask;
	}

    public static string Decode(string path, out byte[] pcm, out int channels,
                               out int sampleRate, out int channelMask)
    {
        pcm = null; channels = 0; sampleRate = 0; channelMask = 0;
        try
        {
            using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
            {
                if (fs.Length < 8) return "CAF: file header is truncated";
                byte[] head = ReadExact(fs, 0, 8);
                if (BinaryRead.Tag(head, 0) != "caff") return "CAF: invalid file signature";
                if (head[4] != 0 || head[5] != 1) return "CAF: unsupported file version";

                long pos = 8, descOffset = -1, descSize = 0, dataOffset = -1, dataSize = -1, chanOffset = -1, chanSize = 0;
                for (int guard = 0; guard < 4096 && pos + 12 <= fs.Length; guard++)
                {
                    byte[] ch = ReadExact(fs, pos, 12);
                    string type = BinaryRead.Tag(ch, 0);
                    long size = BE64Signed(ch, 4);
                    long body = pos + 12;
                    if (size < -1) return "CAF: invalid chunk size";
                    if (size == -1) size = fs.Length - body;
                    if (size < 0 || size > fs.Length - body) return "CAF: chunk exceeds file bounds";

                    if (type == "desc")
                    {
                        if (size < 32) return "CAF: description chunk is too short";
                        descOffset = body; descSize = size;
                    }
                    else if (type == "data")
                    {
                        if (size < 4) return "CAF: data chunk has no edit count";
                        // The 4-byte mEditCount only counts how often the file was edited (it keeps related
                        // chunks in sync); the sample data that follows is valid at any value, so ignore it.
                        dataOffset = body + 4; dataSize = size - 4;
                    }
					else if (type == "chan")
					{
						if (size >= 12)
						{
							chanOffset = body;
							chanSize = size;
						}
					}

                    pos = body + size;
                    if (pos >= fs.Length) break;
                }
				if (pos + 12 <= fs.Length) return "CAF: too many chunks (scan limit exceeded)";
                if (descOffset < 0) return "CAF: missing desc chunk";
                if (dataOffset < 0) return "CAF: missing data chunk";
                byte[] desc = ReadExact(fs, descOffset, 32);
                double hz = ReadBEFloat64(desc, 0);
                string format = BinaryRead.Tag(desc, 8);
                uint flags = BinaryRead.BE32(desc, 12);
                uint bytesPerPacket = BinaryRead.BE32(desc, 16);
                uint framesPerPacket = BinaryRead.BE32(desc, 20);
                uint chCount = BinaryRead.BE32(desc, 24);
                uint bitCount = BinaryRead.BE32(desc, 28);

                if (format == "ima4")
                {
                    // QuickTime IMA 4:1 ADPCM: constant-rate packets of 64 frames, 34 bytes per channel,
                    // decoded by the same block decoder the AIFF-C 'ima4' path uses.
                    if (Double.IsNaN(hz) || Double.IsInfinity(hz) || hz < 1 || hz > 768000)
                        return "CAF: invalid sample rate";
                    if (chCount < 1 || chCount > 2) return "CAF: unsupported ima4 channel count";
                    if (framesPerPacket != 64 || bytesPerPacket != 34u * chCount)
                        return "CAF: unsupported ima4 packet geometry";
					int packetBytes = checked(34 * (int)chCount);
                    if (dataSize <= 0 || dataSize > Int32.MaxValue)
                        return "CAF: ima4 data is empty or too large for in-memory playback";
					if (dataSize % packetBytes != 0)
						return "CAF: ima4 data ends with a partial packet";
                    byte[] imaRaw = ReadExact(fs, dataOffset, (int)dataSize);
                    byte[] imaPcm;
                    string imaError = AiffDecoder.DecodeIma4Packets(imaRaw, (int)chCount, out imaPcm);
                    if (imaError != null) return imaError;
                    pcm = imaPcm;
                    channels = (int)chCount;
                    sampleRate = (int)Math.Round(hz);
                    channelMask = DefaultChannelMask(channels);
                    return null;
                }
                if (format != "lpcm") return "CAF: unsupported codec '" + format + "' (PCM, ALAC, IMA4 or AAC required)";
                if (Double.IsNaN(hz) || Double.IsInfinity(hz) || hz < 1 || hz > 768000)
                    return "CAF: invalid sample rate";
                if (chCount < 1 || chCount > 8) return "CAF: unsupported channel count";
                if (framesPerPacket != 1 || bytesPerPacket == 0)
                    return "CAF: unsupported LPCM packet geometry";

                bool isFloat = (flags & FloatFlag) != 0;
                bool little = (flags & LittleEndianFlag) != 0;
                bool isSigned = !isFloat;
                bool nonInterleaved = (flags & NonInterleavedFlag) != 0;
                if (isFloat && bitCount != 32 && bitCount != 64)
                    return "CAF: LPCM float must be 32- or 64-bit";
                if (!isFloat && bitCount != 8 && bitCount != 16 && bitCount != 24 && bitCount != 32)
                    return "CAF: unsupported LPCM integer bit depth";
                int packedBytes = checked((int)((bitCount + 7) / 8));
                int chn = (int)chCount;
                int bytes;
                if ((flags & PackedFlag) != 0)
                {
                    bytes = packedBytes;
                }
                else
                {
                    if (nonInterleaved) bytes = checked((int)bytesPerPacket);
                    else
                    {
                        if (bytesPerPacket % chn != 0) return "CAF: LPCM packet size is not channel-aligned";
                        bytes = checked((int)(bytesPerPacket / chn));
                    }
                }
                if (bytes < packedBytes || bytes > 8)
                    return "CAF: invalid LPCM sample storage size";
                if (isFloat && bytes != (int)(bitCount / 8))
                    return "CAF: float sample storage size is invalid";
                int expectedPacket = nonInterleaved ? bytes : checked(bytes * chn);
                if (bytesPerPacket != (uint)expectedPacket)
                    return "CAF: LPCM bytes-per-packet does not match its format";
                bool alignedHigh = (flags & AlignedHighFlag) != 0;

                if (dataSize <= 0 || dataSize > Int32.MaxValue)
                    return "CAF: PCM data is empty or too large for in-memory playback";
				long frameBytes = (long)bytes * chn;
                if (dataSize % frameBytes != 0)
                    return "CAF: PCM data ends with a partial frame";
                long frames = dataSize / frameBytes;
                if (frames <= 0 || frames > (Int32.MaxValue / (chn * 2L)))
                    return "CAF: decoded PCM is too large for in-memory playback";

                int fallbackMask = DefaultChannelMask(chn);
                int[] order = IdentityOrder(chn);
                int layoutMask = fallbackMask;
                if (chanOffset >= 0 && chanSize <= 4096)
                    layoutMask = ChannelLayoutFromChan(ReadExact(fs, chanOffset, (int)chanSize), chn, fallbackMask, out order);

                byte[] raw = ReadExact(fs, dataOffset, (int)dataSize);
                byte[] output = new byte[checked((int)(frames * chn * 2))];
                long planeBytes = frames * bytes;
                int outPos = 0;
                for (long frame = 0; frame < frames; frame++)
                {
                    for (int c = 0; c < chn; c++)
                    {
                        int srcC = order[c];
                        long sampleIndex = nonInterleaved
                            ? (srcC * planeBytes) + (frame * bytes)
                            : ((frame * chn) + srcC) * bytes;
                        double sample = ReadSample(raw, checked((int)sampleIndex), bytes,
                                                  (int)bitCount, isFloat, isSigned, little, alignedHigh);
                        short value;
                        if (Double.IsNaN(sample) || Double.IsInfinity(sample)) value = 0;
                        else if (sample >= 1.0) value = Int16.MaxValue;
                        else if (sample <= -1.0) value = Int16.MinValue;
                        else value = (short)Math.Max(Int16.MinValue, Math.Min(Int16.MaxValue, Math.Round(sample < 0 ? sample * 32768.0 : sample * 32767.0)));
                        ushort u = unchecked((ushort)value);
                        output[outPos++] = (byte)(u & 0xFF);
                        output[outPos++] = (byte)(u >> 8);
                    }
                }

                pcm = output;
                channels = chn;
                sampleRate = (int)Math.Round(hz);
                channelMask = layoutMask;
                return null;
            }
        }
        catch (OutOfMemoryException)
        {
            pcm = null; channels = 0; sampleRate = 0; channelMask = 0;
            return "CAF: PCM data is too large for in-memory playback";
        }
        catch (Exception ex)
        {
            pcm = null; channels = 0; sampleRate = 0; channelMask = 0;
            return "CAF: " + ex.Message;
        }
    }
}

// ---- Opus (.opus) decoding through the Windows Media Foundation Opus decoder MFT ----
// The Ogg container is parsed here (OggPacketReader); only the codec work is done by the
// decoder that ships with Windows.
public static class OpusMftDecoder
{
    [DllImport("mfplat.dll", ExactSpelling = true)] private static extern int MFStartup(int version, int flags);
    [DllImport("mfplat.dll", ExactSpelling = true)] private static extern int MFShutdown();
    [DllImport("mfplat.dll", ExactSpelling = true)] private static extern int MFCreateMediaType(out IntPtr type);
    [DllImport("mfplat.dll", ExactSpelling = true)] private static extern int MFCreateSample(out IntPtr sample);
    [DllImport("mfplat.dll", ExactSpelling = true)] private static extern int MFCreateMemoryBuffer(int maxLength, out IntPtr buffer);
    [DllImport("mfplat.dll", ExactSpelling = true)]
    private static extern int MFTEnumEx(ref Guid category, int flags, ref RegisterTypeInfo inputType,
        IntPtr outputType, out IntPtr activations, out int count);
    [DllImport("ole32.dll", ExactSpelling = true)] private static extern void CoTaskMemFree(IntPtr p);

    [StructLayout(LayoutKind.Sequential)] private struct RegisterTypeInfo { public Guid Major; public Guid Sub; }
    [StructLayout(LayoutKind.Sequential)] private struct OutputStreamInfo { public uint Flags, Size, Alignment; }
    [StructLayout(LayoutKind.Sequential)] private struct OutputDataBuffer { public uint StreamId; public IntPtr Sample; public uint Status; public IntPtr Events; }

    private const int MF_VERSION = 0x00020070;
    private const int MF_E_NEED_MORE_INPUT = unchecked((int)0xC00D6D72);
    private const int MF_E_STREAM_CHANGE = unchecked((int)0xC00D6D61);
    private static readonly Guid CategoryAudioDecoder = new Guid("9EA73FB4-EF7A-4559-8D5D-719D8F0426C7");
    private static readonly Guid MajorAudio = new Guid("73647561-0000-0010-8000-00AA00389B71");
    private static readonly Guid SubOpus = new Guid("0000704F-0000-0010-8000-00AA00389B71");
    private static readonly Guid SubPcm = new Guid("00000001-0000-0010-8000-00AA00389B71");
    private static readonly Guid SubFloat = new Guid("00000003-0000-0010-8000-00AA00389B71");
    private static readonly Guid MT_MAJOR_TYPE = new Guid("48eba18e-f8c9-4687-bf11-0a74c9f96a8f");
    private static readonly Guid MT_SUBTYPE = new Guid("f7e34c9a-42e8-4714-b74b-cb29d72c35e5");
    private static readonly Guid MT_CHANNELS = new Guid("37e48bf5-645e-4c5b-89de-ada9e29b696a");
    private static readonly Guid MT_RATE = new Guid("5faeeae7-0290-4c31-9e8a-c534f68d9dba");
    private static readonly Guid MT_BITS = new Guid("f2deb57f-40fa-4764-aa33-ed4f2d1ff669");
    private static readonly Guid MT_USER_DATA = new Guid("b6bc765f-4c3b-40a4-bd51-2535b66fe09d");

    // ---- raw COM vtable calls (avoids declaring the large IMFAttributes / IMFTransform interfaces) ----
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] private delegate int D_Ptr(IntPtr self, IntPtr a);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] private delegate int D_Activate(IntPtr self, ref Guid iid, out IntPtr obj);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] private delegate int D_SetGuid(IntPtr self, ref Guid key, ref Guid v);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] private delegate int D_GetGuid(IntPtr self, ref Guid key, out Guid v);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] private delegate int D_SetU32(IntPtr self, ref Guid key, uint v);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] private delegate int D_SetBlob(IntPtr self, ref Guid key, byte[] b, uint n);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] private delegate int D_GetU32(IntPtr self, ref Guid key, out uint v);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] private delegate int D_GetAvail(IntPtr self, uint stream, uint index, out IntPtr type);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] private delegate int D_SetType(IntPtr self, uint stream, IntPtr type, uint flags);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] private delegate int D_OutInfo(IntPtr self, uint stream, out OutputStreamInfo info);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] private delegate int D_Message(IntPtr self, int msg, IntPtr param);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] private delegate int D_ProcIn(IntPtr self, uint stream, IntPtr sample, uint flags);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] private delegate int D_ProcOut(IntPtr self, uint flags, uint count, ref OutputDataBuffer buf, out uint status);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] private delegate int D_I64(IntPtr self, long v);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] private delegate int D_AddBuf(IntPtr self, IntPtr buf);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] private delegate int D_Contig(IntPtr self, out IntPtr buf);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] private delegate int D_Lock(IntPtr self, out IntPtr data, out int max, out int cur);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] private delegate int D_Unlock(IntPtr self);
    [UnmanagedFunctionPointer(CallingConvention.StdCall)] private delegate int D_SetLen(IntPtr self, int n);

    private static T Fn<T>(IntPtr obj, int slot) where T : class
    {
        IntPtr vtbl = Marshal.ReadIntPtr(obj);
        IntPtr fp = Marshal.ReadIntPtr(vtbl, slot * IntPtr.Size);
        return (T)(object)Marshal.GetDelegateForFunctionPointer(fp, typeof(T));
    }
    private static void Hr(int hr, string op) { if (hr < 0) throw new InvalidOperationException(op + " failed: 0x" + hr.ToString("X8")); }
    private static void Release(IntPtr p) { if (p != IntPtr.Zero) Marshal.Release(p); }

    // IMFAttributes slots: GetUINT32=7 GetGUID=10 SetUINT32=21 SetGUID=24 SetBlob=26
    // IMFTransform slots: GetOutputStreamInfo=7 GetOutputAvailableType=14 SetInputType=15 SetOutputType=16
    //                     ProcessMessage=23 ProcessInput=24 ProcessOutput=25
    // IMFSample slots: SetSampleTime=36 SetSampleDuration=38 AddBuffer=42 ConvertToContiguousBuffer=41
    // IMFMediaBuffer slots: Lock=3 Unlock=4 SetCurrentLength=6

    private static IntPtr NewInputType(int channels, byte[] head)
    {
        IntPtr t; Hr(MFCreateMediaType(out t), "MFCreateMediaType");
        Guid k = MT_MAJOR_TYPE, v = MajorAudio;
        Hr(Fn<D_SetGuid>(t, 24)(t, ref k, ref v), "set major type");
        k = MT_SUBTYPE; v = SubOpus;
        Hr(Fn<D_SetGuid>(t, 24)(t, ref k, ref v), "set subtype");
        k = MT_CHANNELS; Hr(Fn<D_SetU32>(t, 21)(t, ref k, (uint)channels), "set channels");
        k = MT_RATE; Hr(Fn<D_SetU32>(t, 21)(t, ref k, 48000), "set rate");
        k = MT_USER_DATA; Hr(Fn<D_SetBlob>(t, 26)(t, ref k, head, (uint)head.Length), "set user data");
        return t;
    }
	
    // Picks the decoder's 16-bit PCM (preferred) or float output type. Returns true when the format is float.
    private static bool SelectOutput(IntPtr mft)
    {
        IntPtr best = IntPtr.Zero; bool bestFloat = false;
        for (uint i = 0; i < 32; i++)
        {
            IntPtr t;
            if (Fn<D_GetAvail>(mft, 14)(mft, 0, i, out t) < 0) break;
            Guid key = MT_SUBTYPE, sub;
            bool ok = Fn<D_GetGuid>(t, 10)(t, ref key, out sub) >= 0;
            uint bits = 0; Guid bk = MT_BITS; if (ok) Fn<D_GetU32>(t, 7)(t, ref bk, out bits);
            bool isPcm16 = ok && sub == SubPcm && (bits == 16 || bits == 0);
            bool isFloat = ok && sub == SubFloat;
            if (isPcm16) { Release(best); best = t; bestFloat = false; break; }
            if (isFloat && best == IntPtr.Zero) { best = t; bestFloat = true; continue; }
            Release(t);
        }
        if (best == IntPtr.Zero) throw new InvalidOperationException("Opus decoder offers no PCM/float output type");
        try { Hr(Fn<D_SetType>(mft, 16)(mft, 0, best, 0), "SetOutputType"); }
        finally { Release(best); }
        return bestFloat;
    }

    // Number of 48 kHz samples in one Opus packet, from its TOC byte.
    private static int PacketSamples(byte[] p)
    {
        if (p.Length < 1) return 0;
        int toc = p[0], cfg = toc >> 3, c = toc & 3, fs;
        if (cfg < 12) { int[] a = { 480, 960, 1920, 2880 }; fs = a[cfg & 3]; }
        else if (cfg < 16) fs = (cfg & 1) == 0 ? 480 : 960;
        else { int[] a = { 120, 240, 480, 960 }; fs = a[cfg & 3]; }
        int frames = c == 0 ? 1 : (c == 3 ? (p.Length > 1 ? (p[1] & 0x3F) : 0) : 2);
        return fs * frames;
    }

    private static IntPtr CreateDecoder()
    {
        IntPtr m = CreateDecoder(0x01 | 0x10 | 0x40);                 // sync | local | sort-and-filter
        return m != IntPtr.Zero ? m : CreateDecoder(0x01 | 0x02 | 0x04 | 0x10 | 0x40);   // everything the probe enumerated
    }

    private static IntPtr CreateDecoder(int flags)
    {
        RegisterTypeInfo input = new RegisterTypeInfo(); input.Major = MajorAudio; input.Sub = SubOpus;
        Guid cat = CategoryAudioDecoder;
        IntPtr acts = IntPtr.Zero; int count = 0;
        Hr(MFTEnumEx(ref cat, flags, ref input, IntPtr.Zero, out acts, out count), "MFTEnumEx");
        IntPtr mft = IntPtr.Zero;
        try
        {
            if (acts == IntPtr.Zero || count < 1) return IntPtr.Zero;
            Guid iidTransform = new Guid("BF94C121-5B05-4E6F-8000-BA598961414D");   // IID_IMFTransform
            for (int i = 0; i < count && mft == IntPtr.Zero; i++)
            {
                IntPtr act = Marshal.ReadIntPtr(acts, i * IntPtr.Size);
                if (act == IntPtr.Zero) continue;
                IntPtr obj;
                // IMFActivate::ActivateObject is vtable slot 33 (IUnknown 3 + IMFAttributes 30)
                if (Fn<D_Activate>(act, 33)(act, ref iidTransform, out obj) >= 0) mft = obj;
            }
        }
        finally
        {
            if (acts != IntPtr.Zero)
            {
                for (int i = 0; i < count; i++) Release(Marshal.ReadIntPtr(acts, i * IntPtr.Size));
                CoTaskMemFree(acts);
            }
        }
        return mft;
    }

    // Opus channel layouts. Mapping family 1 uses Vorbis channel order; waveOut wants WAVE order.
    private static int[] VorbisToWave(int ch)
    {
        switch (ch)
        {
            case 3: return new int[] { 0, 2, 1 };
            case 4: return new int[] { 0, 1, 2, 3 };
            case 5: return new int[] { 0, 2, 1, 3, 4 };
            case 6: return new int[] { 0, 2, 1, 5, 3, 4 };
            case 7: return new int[] { 0, 2, 1, 6, 5, 3, 4 };
            case 8: return new int[] { 0, 2, 1, 7, 5, 6, 3, 4 };
            default: return null;
        }
    }
    private static int WaveMask(int ch)
    {
        switch (ch)
        {
            case 3: return 0x7;     // FL FR FC
            case 4: return 0x33;    // FL FR BL BR
            case 5: return 0x37;    // FL FR FC BL BR
            case 6: return 0x3F;    // 5.1
            case 7: return 0x70F;   // FL FR FC LFE BC SL SR
            case 8: return 0x63F;   // 7.1
            default: return 0;
        }
    }

    private static int ReadLen(byte[] b, ref int pos)
    {
        if (pos >= b.Length) throw new InvalidDataException("truncated packet");
        int b0 = b[pos++];
		int len;
        if (b0 < 252) 
			len = b0;
		else 
		{	
			if (pos >= b.Length) throw new InvalidDataException("truncated packet");
			len = 4 * b[pos++] + b0;
		}
        if (len > 1275) {
			throw new InvalidDataException("invalid Opus frame length");
		}
		return len;
    }
    private static void WriteLen(MemoryStream o, int len)
    {
        if (len < 252) { o.WriteByte((byte)len); return; }
        int b0 = 252 + (len & 3);
        o.WriteByte((byte)b0); o.WriteByte((byte)((len - b0) >> 2));
    }

    // Splits one self-delimited Opus packet (every stream of a multistream packet except the last)
    // into a standard packet plus the bytes that follow it.
    private static bool SplitSelfDelimited(byte[] b, out byte[] std, out byte[] rest)
    {
        std = null; rest = null;
        try
        {
            if (b.Length < 1) return false;
            int toc = b[0], code = toc & 3, pos = 1;
            MemoryStream o = new MemoryStream();
            o.WriteByte((byte)toc);
            int consumed;
            if (code == 0)
            {
                int len = ReadLen(b, ref pos);
				if (len < 0 || len > b.Length - pos) return false;
                o.Write(b, pos, len); consumed = pos + len;
            }
            else if (code == 1)
            {
                int len = ReadLen(b, ref pos);
				if (len < 0 || len > (b.Length - pos) / 2) return false;
                o.Write(b, pos, 2 * len); consumed = pos + 2 * len;
            }
            else if (code == 2)
            {
                int l1 = ReadLen(b, ref pos), l2 = ReadLen(b, ref pos);
				if (l1 < 0 || l2 < 0 || l1 > b.Length - pos || l2 > b.Length - pos - l1) return false;
                WriteLen(o, l1);
                o.Write(b, pos, l1 + l2); consumed = pos + l1 + l2;
            }
            else
            {
				if (pos >= b.Length) return false;
                int cb = b[pos++];
                int m = cb & 0x3F; 
				if (m < 1 || m > 48) return false;
				bool pad = (cb & 0x40) != 0, vbr = (cb & 0x80) != 0;
                o.WriteByte((byte)cb);
                int padLen = 0;
                if (pad)
                {
                    while (true)
                    {
                        if (pos >= b.Length) return false;
						int pb = b[pos++]; o.WriteByte((byte)pb);
                        if (pb == 255) padLen += 254; else { padLen += pb; break; }
                    }
                }
                int[] lens = new int[m];
                if (vbr) { for (int i = 0; i < m; i++) lens[i] = ReadLen(b, ref pos); }
                else { int l = ReadLen(b, ref pos); for (int i = 0; i < m; i++) lens[i] = l; }
                int total = 0;
                for (int i = 0; i < m; i++) 
				{
					if (lens[i] < 0 || lens[i] > 1275 || lens[i] > b.Length - pos - total) return false;
					
					total += lens[i];
				}
				if (padLen > b.Length - pos - total)
					return false;
                if (vbr) { for (int i = 0; i < m - 1; i++) WriteLen(o, lens[i]); }
                o.Write(b, pos, total);
                pos += total;
                if (padLen > 0) { o.Write(b, pos, padLen); pos += padLen; }
                consumed = pos;
            }
            if (consumed > b.Length) return false;
            std = o.ToArray();
            rest = new byte[b.Length - consumed];
            Buffer.BlockCopy(b, consumed, rest, 0, rest.Length);
            return true;
        }
        catch (Exception) { return false; }
    }

    private static byte[] MakeHead(int ch, int preSkip)
    {
        byte[] h = new byte[19];
        Encoding.ASCII.GetBytes("OpusHead").CopyTo(h, 0);
        h[8] = 1; h[9] = (byte)ch;
        h[10] = (byte)(preSkip & 0xFF); h[11] = (byte)(preSkip >> 8);
        h[12] = 0x80; h[13] = 0xBB;   // 48000 Hz
        return h;
    }

    private static IntPtr OpenStream(int ch, int preSkip, out bool isFloat)
    {
        IntPtr mft = CreateDecoder();
        if (mft == IntPtr.Zero) throw new InvalidOperationException("no usable Media Foundation Opus decoder was found on this Windows install");
        try
        {
            IntPtr inType = NewInputType(ch, MakeHead(ch, preSkip));
            try { Hr(Fn<D_SetType>(mft, 15)(mft, 0, inType, 0), "SetInputType"); }
            finally { Release(inType); }
            isFloat = SelectOutput(mft);
            Hr(Fn<D_Message>(mft, 23)(mft, 0x10000000, IntPtr.Zero), "BEGIN_STREAMING");
            Hr(Fn<D_Message>(mft, 23)(mft, 0x10000003, IntPtr.Zero), "START_OF_STREAM");
            return mft;
        }
        catch { Release(mft); throw; }
    }

    // Defaults preserve the original surround-to-stereo fallback mix.
    public static float DownmixCenterGain = 0.707f;
    public static float DownmixSurroundGain = 0.707f;
    public static float DownmixBackCenterGain = 0.5f;
    public static float DownmixLfeGain = 0.0f;
    public static float DownmixOutputGain = 0.45f;

    // Keep the original API and its exact default mix for existing callers.
    public static byte[] DownmixToStereo(byte[] pcm, int ch, int mask)
    {
        return DownmixToStereo(pcm, ch, mask, 0.707f, 0.707f, 0.5f, 0.0f, 0.45f);
    }

    // Configurable plain stereo mix of an interleaved 16-bit WAVE-ordered stream.
    public static byte[] DownmixToStereo(byte[] pcm, int ch, int mask,
        float centerGain, float surroundGain, float backCenterGain, float lfeGain, float outputGain)
    {
        if (pcm == null || ch < 1 || ch > 8 || pcm.Length % (ch * 2) != 0)
            throw new InvalidDataException("invalid surround PCM buffer");
        if (float.IsNaN(centerGain) || float.IsInfinity(centerGain) || centerGain < 0 || centerGain > 2 ||
            float.IsNaN(surroundGain) || float.IsInfinity(surroundGain) || surroundGain < 0 || surroundGain > 2 ||
            float.IsNaN(backCenterGain) || float.IsInfinity(backCenterGain) || backCenterGain < 0 || backCenterGain > 2 ||
            float.IsNaN(lfeGain) || float.IsInfinity(lfeGain) || lfeGain < 0 || lfeGain > 2 ||
            float.IsNaN(outputGain) || float.IsInfinity(outputGain) || outputGain < 0 || outputGain > 1)
            throw new ArgumentOutOfRangeException("downmix gain", "downmix gains are outside their supported ranges");		
        if (mask == 0 && ch == 1)
		{
			mask = 0x0004; // Unspecified stereo: preserve left/right positions.
		}
		else if (mask == 0 && ch == 2)
		{
			mask = 0x0003; // Unspecified stereo: front left/right.
		}
		else if (mask == 0)
		{
			mask = WaveMask(ch);
		}
        //int[] role = new int[ch];   // 0=L 1=R 2=C 3=LFE 4=back/side L 5=back/side R 6=back centre
        int[] bits = { 0x0001, 0x0002, 0x0004, 0x0008, 0x0010, 0x0020, 0x0040, 0x0080, 0x0100, 0x0200, 0x0400 };
        int[] roles = { 0, 1, 2, 3, 4, 5, 0, 1, 6, 4, 5 };
        //int c = 0;
		int[] channelRoles = new int[ch];
		int channelIndex = 0;
		int recognizedMask = 0;
		for (int i = 0; i < bits.Length; i++)
			recognizedMask |= bits[i];
		if ((mask & ~recognizedMask) != 0)
		{
			throw new InvalidDataException("The speaker mask contains unsupported speaker positions.");
		}
		for (int i = 0; i < bits.Length; i++)
		{
			if ((mask & bits[i]) == 0)
				continue;
			if (channelIndex >= ch)
				throw new InvalidDataException("The speaker mask contains more positions than the number of audio channels.");
			channelRoles[channelIndex++] = roles[i];
		}
		if (channelIndex != ch)
		{
			throw new InvalidDataException("The speaker mask does not match the number of audio channels.");
		}
        int frames = pcm.Length / (ch * 2);
        byte[] o = new byte[frames * 4];
        for (int f = 0; f < frames; f++)
        {
            float l = 0, r = 0;
            for (int k = 0; k < ch; k++)
            {
                float v = (short)(pcm[(f * ch + k) * 2] | pcm[(f * ch + k) * 2 + 1] << 8);
                switch (channelRoles[k])
                {
                    case 0: l += v; break;
                    case 1: r += v; break;
                    case 2: l += v * centerGain; r += v * centerGain; break;
                    case 3: l += v * lfeGain; r += v * lfeGain; break;
                    case 4: l += v * surroundGain; break;
                    case 5: r += v * surroundGain; break;
                    case 6: l += v * backCenterGain; r += v * backCenterGain; break;
                }
            }
            l *= outputGain; r *= outputGain;
			float positivePeak = Math.Max(
				Math.Max(l, 0.0f),
				Math.Max(r, 0.0f));
			float negativePeak = Math.Max(
				Math.Max(-l, 0.0f),
				Math.Max(-r, 0.0f));
			float limiterGain = 1.0f;
			if (positivePeak > 32767.0f)
				limiterGain = Math.Min(limiterGain, 32767.0f / positivePeak);
			if (negativePeak > 32768.0f)
				limiterGain = Math.Min(limiterGain, 32768.0f / negativePeak);
			l *= limiterGain;
			r *= limiterGain;
            int sl = (int)Math.Round(l), sr = (int)Math.Round(r);
            if (sl > 32767) sl = 32767; else if (sl < -32768) sl = -32768;
            if (sr > 32767) sr = 32767; else if (sr < -32768) sr = -32768;
            o[f * 4] = (byte)(sl & 0xFF); o[f * 4 + 1] = (byte)((sl >> 8) & 0xFF);
            o[f * 4 + 2] = (byte)(sr & 0xFF); o[f * 4 + 3] = (byte)((sr >> 8) & 0xFF);
        }
        return o;
    }

    // ---- Opus Ambisonics (RFC 8486, mapping families 2 and 3) ----
    // Allowed channel counts are (n+1)^2 + 2j for order n = 0..14 and j = 0|1 (non-diegetic stereo present).
    // ACN/SN3D components come first, then the optional Ls/Rs pair.
    private static bool AmbisonicsLayout(int ch, out int ambisonicChannels, out bool hasNonDiegeticStereo)
    {
        ambisonicChannels = 0; hasNonDiegeticStereo = false;
        for (int n = 0; n <= 14; n++)
        {
            int count = (n + 1) * (n + 1);
            if (ch == count) { ambisonicChannels = count; return true; }
            if (ch == count + 2) { ambisonicChannels = count; hasNonDiegeticStereo = true; return true; }
        }
        return false;
    }

    private static int S16(byte[] b, int o) { return (short)(b[o] | (b[o + 1] << 8)); }
    private static int Clip16(float v)
    {
        // (int)Math.Round(NaN or +/-Infinity) is int.MinValue, which would turn into a full-scale click.
        if (float.IsNaN(v)) return 0;
        if (v >= 32767.0f) return 32767;
        if (v <= -32768.0f) return -32768;
        int s = (int)Math.Round(v);
        return s > 32767 ? 32767 : (s < -32768 ? -32768 : s);
    }
	private static float ReadAmbisonicSample(byte[] pcm, int offset, bool isFloat)
	{
		if (isFloat)
			return BitConverter.ToSingle(pcm, offset);

		return S16(pcm, offset) / 32768.0f;
	}

    // RFC 8486 section 4 stereo downmix (Figures 5 and 6).
    // pcm is interleaved 16-bit with the compact channel set [W][Y if order >= 1][Ls Rs if non-diegetic stereo]:
    //   no stereo : L = 0.5 W + 0.5 Y                R = 0.5 W - 0.5 Y
    //   stereo    : L = 0.25 W + 0.25 Y + 0.5 Ls     R = 0.25 W - 0.25 Y + 0.5 Rs
    // Higher-order components (ACN 2 and up) have zero weight, so they are never decoded or stored.
    private static byte[] DownmixAmbisonicsToStereo(byte[] pcm, bool hasY, bool hasStereo, bool isFloat)
	{
		int cc = 1 + (hasY ? 1 : 0) + (hasStereo ? 2 : 0);
		int bytesPerSample = isFloat ? 4 : 2;

		if (pcm == null || (pcm.Length % (cc * bytesPerSample)) != 0)
			throw new InvalidDataException("invalid Ambisonic PCM buffer");

		int frames = pcm.Length / (cc * bytesPerSample);
		byte[] output = new byte[frames * 4];

		for (int f = 0; f < frames; f++)
		{
			int o = f * cc * bytesPerSample;
			float w = ReadAmbisonicSample(pcm, o, isFloat);
			float y = hasY ? ReadAmbisonicSample(pcm, o + bytesPerSample, isFloat) : 0.0f;

			float left, right;

			if (hasStereo)
			{
				float ls = ReadAmbisonicSample(pcm, o + (cc - 2) * bytesPerSample, isFloat);
				float rs = ReadAmbisonicSample(pcm, o + (cc - 1) * bytesPerSample, isFloat);

				left = 0.25f * w + 0.25f * y + 0.5f * ls;
				right = 0.25f * w - 0.25f * y + 0.5f * rs;
			}
			else if (hasY)
			{
				left = 0.5f * w + 0.5f * y;
				right = 0.5f * w - 0.5f * y;
			}
			else
			{
				left = w;
				right = w;
			}

			int l = Clip16(left * 32768.0f);
			int r = Clip16(right * 32768.0f);
			int d = f * 4;

			output[d] = (byte)(l & 0xFF);
			output[d + 1] = (byte)((l >> 8) & 0xFF);
			output[d + 2] = (byte)(r & 0xFF);
			output[d + 3] = (byte)((r >> 8) & 0xFF);
		}

		return output;
	}

    // Drops encoder pre-skip and trailing padding (final granule position, 48 kHz frames).
    private static byte[] TrimPcm(byte[] all, int frameBytes, int preSkip, long eosGranule)
    {
        long audible = eosGranule >= 0 ? Math.Max(0, eosGranule - preSkip) : -1;
        return TrimPcmFrames(all, frameBytes, preSkip, audible);
    }

    // Removes the first skipFrames frames and keeps at most audibleFrames frames after that (-1 = no limit).
    private static byte[] TrimPcmFrames(byte[] all, int frameBytes, long skipFrames, long audibleFrames)
    {
        long total = all.Length;
        long start = Math.Min(total, Math.Max(0, skipFrames) * frameBytes);
        long end = total;
        if (audibleFrames >= 0 && start + audibleFrames * frameBytes < end) end = start + audibleFrames * frameBytes;
        long len = end - start;
        if (len <= 0) return null;
        byte[] pcm = new byte[len];
        Buffer.BlockCopy(all, (int)start, pcm, 0, (int)len);
        return pcm;
    }

    public static string Decode(string path, out byte[] pcm, out int channels, out int rate, out int channelMask)
    {
        pcm = null; channels = 0; rate = 0; channelMask = 0;
        bool started = false; IntPtr[] mfts = null;
        try
        {
            int hr0 = MFStartup(MF_VERSION, 0);
            if (hr0 < 0) return "Media Foundation startup failed: 0x" + hr0.ToString("X8");
            started = true;

            using (FileStream fin = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 65536))
            {
                OggPacketReader ogg = new OggPacketReader(new BufferedStream(fin, 65536));
                byte[] head = ogg.NextPacket();
                if (head == null) return "empty or invalid Ogg file";
                if (head.Length < 19 || Encoding.ASCII.GetString(head, 0, 8) != "OpusHead") return "file does not contain Opus audio";
                // RFC 7845 5.1: the upper four bits are the major version
                if ((head[8] >> 4) != 0) return "unsupported Opus header version " + head[8];
                int ch = head[9];
                int preSkip = head[10] | head[11] << 8;
                int gainQ8 = (short)(head[16] | head[17] << 8);
                int family = head[18];
                if (family == 255)
                    return "Opus mapping family 255 uses discrete channels with no defined speaker positions; playback is unsupported";

                int N, M; byte[] map = null;
                int ambi = 0; bool stereoNd = false;
                bool ambisonic = (family == 2 || family == 3);
                if (family == 0)
                {
                    if (ch < 1 || ch > 2) return "invalid Opus header (family 0 allows 1 or 2 channels)";
                    N = 1; M = ch == 2 ? 1 : 0; map = ch == 1 ? new byte[] { 0 } : new byte[] { 0, 1 };
                }
                else if (family == 1 || family == 2)
                {
                    if (family == 1 && (ch < 1 || ch > 8)) return "only 1 to 8 Opus surround channels can be played (found " + ch + ")";
                    if (family == 2 && !AmbisonicsLayout(ch, out ambi, out stereoNd))
                        return "invalid Opus Ambisonics channel count " + ch + " (allowed: (n+1)^2 or (n+1)^2+2, n = 0..14)";
                    if (head.Length < 21 + ch) return "truncated Opus channel mapping table";
                    N = head[19]; M = head[20];
                    if (N < 1 || M > N) return "invalid Opus stream counts";
                    map = new byte[ch]; Array.Copy(head, 21, map, 0, ch);
                    for (int i = 0; i < ch; i++) if (map[i] != 255 && map[i] >= N + M) return "invalid Opus channel mapping";
                }
                else if (family == 3)
                {
                    if (!AmbisonicsLayout(ch, out ambi, out stereoNd))
                        return "invalid Opus Ambisonics channel count " + ch + " (allowed: (n+1)^2 or (n+1)^2+2, n = 0..14)";
                    if (head.Length < 21) return "truncated Opus channel mapping table";
                    N = head[19]; M = head[20];
                    if (N < 1 || M > N) return "invalid Opus stream counts";
                    if (head.Length < 21 + 2 * (N + M) * ch) return "truncated Opus demixing matrix";
                }
                else return "unsupported Opus channel mapping family " + family;

                byte[] tags = ogg.NextPacket();
                if (tags == null || tags.Length < 8 || Encoding.ASCII.GetString(tags, 0, 8) != "OpusTags") return "missing OpusTags header";

                // Ambisonics: only W, Y (and Ls/Rs) have non-zero weight in the stereo downmix, so work out
                // which decoded channels (and therefore which streams) are actually needed.
                int rows = 0; int[][] rowJ = null; float[][] rowW = null;
                bool[] need = new bool[N];
                if (!ambisonic) { for (int i = 0; i < N; i++) need[i] = true; }
                else
                {
                    rows = (ambi > 1 ? 2 : 1) + (stereoNd ? 2 : 0);
                    int[] rowCh = new int[rows]; int rr = 0;
                    rowCh[rr++] = 0;
                    if (ambi > 1) rowCh[rr++] = 1;
                    if (stereoNd) { rowCh[rr++] = ambi; rowCh[rr++] = ambi + 1; }
                    rowJ = new int[rows][]; rowW = new float[rows][];
                    int K = N + M;
                    for (int r = 0; r < rows; r++)
                    {
                        if (family == 2)
                        {
                            int j = map[rowCh[r]];
                            if (j == 255) { rowJ[r] = new int[0]; rowW[r] = new float[0]; }
                            else { rowJ[r] = new int[] { j }; rowW[r] = new float[] { 1.0f }; }
                        }
                        else
                        {
                            // Family 3: S = D X, D has C rows and K columns, stored column-major as Q15.
                            List<int> js = new List<int>(); List<float> ws = new List<float>();
                            for (int k = 0; k < K; k++)
                            {
                                int v = S16(head, 21 + 2 * (k * ch + rowCh[r]));
                                if (v != 0) { js.Add(k); ws.Add(v / 32768.0f); }
                            }
                            rowJ[r] = js.ToArray(); rowW[r] = ws.ToArray();
                        }
                        for (int e = 0; e < rowJ[r].Length; e++)
                        {
                            int j = rowJ[r][e];
                            need[j < 2 * M ? j / 2 : j - M] = true;
                        }
                    }
                    bool any = false;
                    for (int i = 0; i < N; i++) any |= need[i];
                    if (!any) need[0] = true;   // every needed channel is silent; still decode one stream for timing
                }
                int ref0 = 0;
                while (!need[ref0]) ref0++;

                mfts = new IntPtr[N];
                bool[] isFloat = new bool[N];
                MemoryStream[] outs = new MemoryStream[N];
                int[] sch = new int[N];
                for (int i = 0; i < N; i++)
                {
                    sch[i] = i < M ? 2 : 1;
                    if (!need[i]) continue;
                    outs[i] = new MemoryStream();
                    // Pre-skip 0: the decoder must not trim anything itself (its own trimming leaves a click after the first packet).
                    mfts[i] = OpenStream(sch[i], 0, out isFloat[i]);
                }

                long totalIn = 0; int dummy = 0;
                byte[] p; bool stop = false;
                while (!stop && (p = ogg.NextPacket()) != null)
                {
                    if (p.Length == 0) continue;
                    byte[] rest = p; int n = 0;
                    for (int i = 0; i < N && !stop; i++)
                    {
                        byte[] std;
                        if (i < N - 1)
                        {
                            if (!SplitSelfDelimited(rest, out std, out rest)) { if (outs[ref0].Length > 0) { stop = true; break; } return "corrupt Opus multistream packet"; }
                        }
                        else std = rest;
                        if (i == 0) n = PacketSamples(std);
                        if (!need[i]) continue;
                        IntPtr sample = MakeInputSample(std, totalIn, n);
                        try
                        {
                            int hr = Fn<D_ProcIn>(mfts[i], 24)(mfts[i], 0, sample, 0);
                            if (hr < 0) { if (outs[ref0].Length > 0) { stop = true; break; } Hr(hr, "ProcessInput"); }
                        }
                        finally { Release(sample); }
                        Drain(mfts[i], outs[i], ref isFloat[i], 1.0f, ref dummy);
                    }
                    totalIn += n;
                }
                for (int i = 0; i < N; i++)
                {
                    if (!need[i]) continue;
                    Hr(Fn<D_Message>(mfts[i], 23)(mfts[i], 1, IntPtr.Zero), "DRAIN");
                    Drain(mfts[i], outs[i], ref isFloat[i], 1.0f, ref dummy);
                }

                long frames = long.MaxValue;
                for (int i = 0; i < N; i++) if (need[i]) frames = Math.Min(frames, outs[i].Length / (2 * sch[i]));
                if (frames <= 0) return "no audio data decoded";
                // The Windows decoder removes the pre-skip announced in the header by itself. Measure how many
                // frames it really dropped (input samples - output frames) and only trim what is left, so the
                // pre-skip is removed exactly once whichever way the decoder behaves.
                //long mftSkipped = Math.Max(0, Math.Min((long)preSkip, totalIn - frames));
                //long remainingSkip = preSkip - mftSkipped;
				long remainingSkip = preSkip;
                long audibleFrames = ogg.EosGranule >= 0 ? Math.Max(0, ogg.EosGranule - preSkip) : -1;
                int outCh = ambisonic ? rows : ch;
                if (frames * outCh * 2 > Int32.MaxValue) return "decoded audio is too large for in-memory playback";
                byte[][] buf = new byte[N][];
                for (int i = 0; i < N; i++) if (need[i]) buf[i] = outs[i].GetBuffer();
                float gain = (float)Math.Pow(10.0, gainQ8 / (20.0 * 256.0));
                bool applyGain = Math.Abs(gain - 1.0f) > 0.0001f;
                byte[] all = new byte[frames * outCh * 2];

                if (!ambisonic)
                {
                    // Mix the decoded streams into the output channel order.
                    int[] perm = family == 1 ? VorbisToWave(ch) : null;
                    for (int o = 0; o < ch; o++)
                    {
                        int m = map[perm != null ? perm[o] : o];
                        if (m == 255) continue;   // silent channel
                        int st, sc;
                        if (m < 2 * M) { st = m / 2; sc = m % 2; } else { st = m - M; sc = 0; }
                        byte[] src = buf[st]; int sstep = sch[st] * 2;
                        for (long f = 0; f < frames; f++)
                        {
                            long si = f * sstep + sc * 2, di = (f * ch + o) * 2;
                            if (!applyGain) { all[di] = src[si]; all[di + 1] = src[si + 1]; }
                            else
                            {
                                int s = Clip16((short)(src[si] | src[si + 1] << 8) * gain);
                                all[di] = (byte)(s & 0xFF); all[di + 1] = (byte)((s >> 8) & 0xFF);
                            }
                        }
                    }
                    byte[] trimmed = TrimPcmFrames(all, ch * 2, remainingSkip, audibleFrames);
                    if (trimmed == null) return "no audio data decoded";
                    pcm = trimmed; channels = ch; channelMask = WaveMask(ch);
                }
                else
                {
                    // Build the compact [W][Y][Ls Rs] buffer from the decoded channels (family 2: a channel pick,
                    // family 3: a Q15 matrix row), then apply the RFC 8486 stereo downmix.
                    for (int r = 0; r < rows; r++)
                    {
                        int cnt = rowJ[r].Length;
                        int[] st = new int[cnt], off = new int[cnt], step = new int[cnt];
                        for (int e = 0; e < cnt; e++)
                        {
                            int j = rowJ[r][e];
                            if (j < 2 * M) { st[e] = j / 2; off[e] = (j % 2) * 2; } else { st[e] = j - M; off[e] = 0; }
                            step[e] = sch[st[e]] * 2;
                        }
                        for (long f = 0; f < frames; f++)
                        {
                            float acc = 0.0f;
                            for (int e = 0; e < cnt; e++)
                            {
                                byte[] src = buf[st[e]]; long si = f * step[e] + off[e];
                                acc += rowW[r][e] * (short)(src[si] | src[si + 1] << 8);
                            }
                            int s = Clip16(applyGain ? acc * gain : acc);
                            long di = (f * rows + r) * 2;
                            all[di] = (byte)(s & 0xFF); all[di + 1] = (byte)((s >> 8) & 0xFF);
                        }
                    }
                    byte[] trimmed = TrimPcmFrames(all, rows * 2, remainingSkip, audibleFrames);
                    if (trimmed == null) return "no audio data decoded";
                    if (ch == 1) { pcm = trimmed; channels = 1; }
                    else { pcm = DownmixAmbisonicsToStereo(trimmed, ambi > 1, stereoNd, false); channels = 2; }
                    channelMask = 0;
                }
                rate = 48000;
                return null;
            }
        }
        catch (Exception ex) { pcm = null; return "Opus: " + ex.Message; }
        finally
        {
            if (mfts != null)
            {
                for (int i = 0; i < mfts.Length; i++)
                {
                    if (mfts[i] == IntPtr.Zero) continue;
                    try { Fn<D_Message>(mfts[i], 23)(mfts[i], 0x10000002, IntPtr.Zero); } catch { }
                    Release(mfts[i]);
                }
            }
            if (started) MFShutdown();
        }
    }

    private static IntPtr MakeInputSample(byte[] packet, long startSamples, int nSamples)
    {
        IntPtr buf; Hr(MFCreateMemoryBuffer(packet.Length, out buf), "MFCreateMemoryBuffer");
        IntPtr sample = IntPtr.Zero;
        try
        {
            IntPtr data; int max, cur;
            Hr(Fn<D_Lock>(buf, 3)(buf, out data, out max, out cur), "buffer Lock");
            Marshal.Copy(packet, 0, data, packet.Length);
            Fn<D_Unlock>(buf, 4)(buf);
            Hr(Fn<D_SetLen>(buf, 6)(buf, packet.Length), "SetCurrentLength");
            Hr(MFCreateSample(out sample), "MFCreateSample");
            Hr(Fn<D_AddBuf>(sample, 42)(sample, buf), "AddBuffer");
            Fn<D_I64>(sample, 36)(sample, startSamples * 10000000L / 48000L);
            if (nSamples > 0) Fn<D_I64>(sample, 38)(sample, nSamples * 10000000L / 48000L);
            return sample;
        }
        catch { Release(sample); throw; }
        finally { Release(buf); }
    }

    // Pulls every available output sample and appends it as 16-bit little-endian PCM.
    private static void Drain(IntPtr mft, MemoryStream fout, ref bool isFloat, float gain, ref int outCh)
    {
        OutputStreamInfo info; Hr(Fn<D_OutInfo>(mft, 7)(mft, 0, out info), "GetOutputStreamInfo");
        bool provides = (info.Flags & 0x100) != 0;   // MFT_OUTPUT_STREAM_PROVIDES_SAMPLES
        for (int guard = 0; guard < 100000; guard++)
        {
            OutputDataBuffer odb = new OutputDataBuffer();
            IntPtr mine = IntPtr.Zero, mineBuf = IntPtr.Zero;
            if (!provides)
            {
                int size = (int)Math.Max(info.Size, 192000u);
                Hr(MFCreateSample(out mine), "MFCreateSample");
                Hr(MFCreateMemoryBuffer(size, out mineBuf), "MFCreateMemoryBuffer");
                Hr(Fn<D_AddBuf>(mine, 42)(mine, mineBuf), "AddBuffer");
                odb.Sample = mine;
            }
            uint status;
            int hr = Fn<D_ProcOut>(mft, 25)(mft, 0, 1, ref odb, out status);
            try
            {
                if (hr == MF_E_NEED_MORE_INPUT) return;
                if (hr == MF_E_STREAM_CHANGE) { isFloat = SelectOutput(mft); continue; }
                Hr(hr, "ProcessOutput");
                if (odb.Sample != IntPtr.Zero) AppendSample(odb.Sample, fout, isFloat, gain);
            }
            finally
            {
                if (provides) Release(odb.Sample);
                Release(mineBuf); Release(mine);
                Release(odb.Events);
            }
        }
    }

    private static void AppendSample(IntPtr sample, MemoryStream fout, bool isFloat, float gain)
    {
        IntPtr buf; Hr(Fn<D_Contig>(sample, 41)(sample, out buf), "ConvertToContiguousBuffer");
        try
        {
            IntPtr data; int max, cur;
            Hr(Fn<D_Lock>(buf, 3)(buf, out data, out max, out cur), "output Lock");
            try
            {
                if (cur <= 0) return;
                byte[] raw = new byte[cur];
                Marshal.Copy(data, raw, 0, cur);
                if (isFloat)
                {
                    int n = cur / 4; byte[] o = new byte[n * 2];
                    for (int i = 0; i < n; i++)
                    {
                        float f = BitConverter.ToSingle(raw, i * 4) * gain * 32768.0f;
                        int s = Clip16(f);
                        //if (s > 32767) s = 32767; else if (s < -32768) s = -32768;
                        o[i * 2] = (byte)(s & 0xFF); o[i * 2 + 1] = (byte)((s >> 8) & 0xFF);
                    }
                    fout.Write(o, 0, o.Length);
                }
                else if (Math.Abs(gain - 1.0f) > 0.0001f)
                {
                    int n = cur / 2;
                    for (int i = 0; i < n; i++)
                    {
                        int s = (int)Math.Round((short)(raw[i * 2] | raw[i * 2 + 1] << 8) * gain);
                        if (s > 32767) s = 32767; else if (s < -32768) s = -32768;
                        raw[i * 2] = (byte)(s & 0xFF); raw[i * 2 + 1] = (byte)((s >> 8) & 0xFF);
                    }
                    fout.Write(raw, 0, n * 2);
                }
                else fout.Write(raw, 0, cur & ~1);
            }
            finally { Fn<D_Unlock>(buf, 4)(buf); }
        }
        finally { Release(buf); }
    }
}

// ---- Managed audio decoders --------------------------

// ---- OggPCM (Xiph OggPCM Draft 2 mapping) ------------------------------
// Retains the comment packet and every optional header while decoding the
// interleaved PCM payload. Channel-map metadata is parsed and retained; raw
// channel order is preserved unless a renderer explicitly applies a map.
internal static class OggPcmDecoder
{
    public static byte[] LastMainHeader { get; private set; }
    public static byte[] LastCommentPacket { get; private set; }
    public static string LastVendor { get; private set; }
    public static string[] LastComments { get; private set; }
    public static byte[][] LastExtraHeaders { get; private set; }
    public static int LastCommentTrailingBytes { get; private set; }
    public static string LastHeaderSummary { get; private set; }

    private static uint LE32(byte[] b, ref int o)
    {
        if (o < 0 || o > b.Length - 4) throw new InvalidDataException("truncated OggPCM comment field");
        uint v = (uint)(b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24));
        o += 4; return v;
    }
    private static string ReadUtf8(byte[] b, ref int o, uint count)
    {
        if (count > Int32.MaxValue || o < 0 || count > (uint)(b.Length - o))
            throw new InvalidDataException("truncated OggPCM comment string");
        string value = new UTF8Encoding(false, true).GetString(b, o, (int)count);
        o += (int)count; return value;
    }
    private static void ParseComments(byte[] packet)
    {
        if (packet == null) throw new InvalidDataException("missing OggPCM comment packet");
        int o = 0;
        uint vendorLength = LE32(packet, ref o);
        LastVendor = ReadUtf8(packet, ref o, vendorLength);
        uint count = LE32(packet, ref o);
        if (count > 100000) throw new InvalidDataException("OggPCM comment count is unreasonable");
        List<string> comments = new List<string>();
        for (uint i = 0; i < count; i++)
        {
            uint n = LE32(packet, ref o);
            comments.Add(ReadUtf8(packet, ref o, n));
        }
        // Keep any trailing bytes too: the packet is retained by the Ogg reader
        // contract only through parsed values, so non-empty trailing data is
        // recorded in the summary instead of being silently interpreted.
        LastCommentTrailingBytes = packet.Length - o;
        LastCommentPacket = (byte[])packet.Clone();
        LastComments = comments.ToArray();
    }
    private static string DescribeExtraHeader(byte[] h, int index, int channels)
    {
        if (h == null || h.Length < 4) return "extra header " + index + ": shorter than header ID";
        uint id = BinaryRead.BE32(h, 0);
        if (id == 0 || id == 1)
        {
            if (h.Length < 8) return "extra header " + index + ": truncated channel-map version";
            int major = BinaryRead.BE16(h, 4), minor = BinaryRead.BE16(h, 6);
            int stride = id == 0 ? 8 : 12;
            if ((h.Length - 8) % stride != 0) return "extra header " + index + ": malformed channel-map entries";
            int entries = (h.Length - 8) / stride;
            for (int n = 0, o = 8; n < entries; n++, o += stride)
            {
                uint physical = BinaryRead.BE32(h, o);
                if (physical >= channels) return "extra header " + index + ": channel index " + physical + " is outside the stream";
            }
            return "extra header " + index + ": " + (id == 0 ? "channel mapping" : "channel conversion") +
                " v" + major + "." + minor + ", " + entries + " entr(y/ies)";
        }
        return "extra header " + index + ": unknown ID 0x" + id.ToString("X8") + " (retained)";
    }
    public static bool IsOggPcm(string path)
    {
        try
        {
            using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read))
            {
                OggPacketReader ogg = new OggPacketReader(new BufferedStream(fs, 4096));
                byte[] p = ogg.NextPacket();
                return p != null && p.Length >= 8 && Encoding.ASCII.GetString(p, 0, 8) == "PCM     ";
            }
        }
        catch { return false; }
    }
    // Convert OggPCM logical channel types to Windows speaker-mask bits.
    // Only direct speaker feeds are handled here; conversion matrices are separate.
    private static bool TryGetWaveSpeakerBit(uint type, out int bit)
    {
        switch (type)
        {
            case 0x00000000: bit = 0x0001; return true; // Stereo left / front left
            case 0x00000001: bit = 0x0002; return true; // Stereo right / front right
            case 0x00000002: bit = 0x0040; return true; // Quad front left
            case 0x00000003: bit = 0x0080; return true; // Quad front right
            case 0x00000100: bit = 0x0004; return true; // Screen center
            case 0x00000102: bit = 0x0004; return true; // Front center
            case 0x00000200: bit = 0x0008; return true; // LFE
            case 0x00000300: bit = 0x0010; return true; // ITU back left
            case 0x00000301: bit = 0x0020; return true; // ITU back right
            case 0x0000030A: bit = 0x0010; return true; // Back stereo left
            case 0x0000030B: bit = 0x0020; return true; // Back stereo right
            case 0x00000500: bit = 0x0100; return true; // Back center
            case 0x00000600: bit = 0x0200; return true; // Side left
            case 0x00000601: bit = 0x0400; return true; // Side right
            default: bit = 0; return false;
        }
    }

    // Produces PCM channel order in ascending WAVE speaker-mask bit order.
    private static bool BuildSpeakerOrder(uint[] logicalTypes, int channels,
        out int[] outputToInput, out int channelMask)
    {
        outputToInput = null;
        channelMask = 0;
        if (logicalTypes == null || logicalTypes.Length != channels) return false;

        Dictionary<int, int> sourceForSpeaker = new Dictionary<int, int>();
        for (int input = 0; input < channels; input++)
        {
            int bit;
            if (!TryGetWaveSpeakerBit(logicalTypes[input], out bit)) return false;
            // OggPCM specifies that the first channel associated with a logical
            // channel type is the one that defines that type.
            if (!sourceForSpeaker.ContainsKey(bit)) sourceForSpeaker.Add(bit, input);
        }

        int[] targetBits;
        switch (channels)
        {
            case 1: targetBits = new int[] { 0x0004 }; break; // mono center
            case 2: targetBits = new int[] { 0x0001, 0x0002 }; break;
            case 6: targetBits = new int[] { 0x0001, 0x0002, 0x0004, 0x0008, 0x0010, 0x0020 }; break;
            case 7: targetBits = new int[] { 0x0001, 0x0002, 0x0004, 0x0008, 0x0010, 0x0020, 0x0100 }; break;
            case 8: targetBits = new int[] { 0x0001, 0x0002, 0x0004, 0x0008, 0x0010, 0x0020, 0x0200, 0x0400 }; break;
            default: return false;
        }

        int[] order = new int[channels];
        int mask = 0;
        for (int output = 0; output < channels; output++)
        {
            int input;
            if (!sourceForSpeaker.TryGetValue(targetBits[output], out input)) return false;
            order[output] = input;
            mask |= targetBits[output];
        }
        if (sourceForSpeaker.Count != channels) return false;
        outputToInput = order;
        channelMask = mask;
        return true;
    }

private static bool TryBuildDefaultSpeakerOrder(int channels,
        out int[] outputToInput, out int channelMask)
    {
        uint[] logicalTypes = null;
        switch (channels)
        {
            case 1: logicalTypes = new uint[] { 0x00000100 }; break;
            case 2: logicalTypes = new uint[] { 0x00000000, 0x00000001 }; break;
            case 6: logicalTypes = new uint[] { 0x00000000, 0x00000001, 0x00000100, 0x00000200, 0x00000300, 0x00000301 }; break;
            case 7: logicalTypes = new uint[] { 0x00000000, 0x00000001, 0x00000100, 0x00000200, 0x00000300, 0x00000301, 0x00000500 }; break;
            case 8: logicalTypes = new uint[] { 0x00000000, 0x00000001, 0x00000100, 0x00000200, 0x0000030A, 0x0000030B, 0x00000600, 0x00000601 }; break;
            default:
                outputToInput = null; channelMask = 0; return false;
        }
        return BuildSpeakerOrder(logicalTypes, channels, out outputToInput, out channelMask);
    }

private static bool TrySpeakerBit(uint logical, out int bit)
    {
        return TryGetWaveSpeakerBit(logical, out bit);
    }

    // Builds a physical-input -> WAVE-speaker matrix from either OggPCM mapping
    // header. Unsupported logical channel types cause this alternative to be skipped.
    private static bool TryBuildMatrixHeader(byte[] h, int inputChannels,
        out double[,] matrix, out int outputChannels, out int channelMask)
    {
        matrix = null; outputChannels = 0; channelMask = 0;
        if (h == null || h.Length < 8) return false;
        uint id = BinaryRead.BE32(h, 0);
        int stride = id == 0 ? 8 : (id == 1 ? 12 : 0);
        if (stride == 0 || BinaryRead.BE16(h, 4) != 0 || BinaryRead.BE16(h, 6) != 0 ||
            (h.Length - 8) % stride != 0) return false;

        SortedDictionary<int, double[]> routes = new SortedDictionary<int, double[]>();
        HashSet<string> seenPairs = new HashSet<string>();
        bool[] directPhysical = new bool[inputChannels];
        HashSet<uint> directLogical = new HashSet<uint>();
        for (int o = 8; o < h.Length; o += stride)
        {
            uint physical = BinaryRead.BE32(h, o);
            uint logical = BinaryRead.BE32(h, o + 4);
            if (physical >= (uint)inputChannels) return false;
            int bit;
            if (!TrySpeakerBit(logical, out bit)) return false;

            if (id == 0)
            {
                if (directPhysical[(int)physical]) continue;
                directPhysical[(int)physical] = true;
                if (!directLogical.Add(logical)) continue;
            }
            string pair = physical.ToString() + ":" + logical.ToString();
            if (!seenPairs.Add(pair)) continue; // first coefficient for pair wins
            double coefficient = id == 0 ? 1.0 : unchecked((int)BinaryRead.BE32(h, o + 8)) / 65536.0;
            double[] row;
            if (!routes.TryGetValue(bit, out row))
            {
                row = new double[inputChannels];
                routes.Add(bit, row);
            }
            row[(int)physical] += coefficient;
            if (id == 0) directPhysical[(int)physical] = true;
        }

        if (routes.Count == 0 || routes.Count > 8) return false;
        matrix = new double[routes.Count, inputChannels];
        int r = 0;
        foreach (KeyValuePair<int, double[]> item in routes)
        {
            channelMask |= item.Key;
            for (int c = 0; c < inputChannels; c++) matrix[r, c] = item.Value[c];
            r++;
        }
        outputChannels = routes.Count;
        return true;
    }

    private static bool TryBuildDefaultMatrix(int inputChannels,
        out double[,] matrix, out int outputChannels, out int channelMask)
    {
        matrix = null; outputChannels = 0; channelMask = 0;
        int[] order;
        int ignoredMask;
        if (TryBuildDefaultSpeakerOrder(inputChannels, out order, out ignoredMask))
        {
            matrix = new double[inputChannels, inputChannels];
            for (int o = 0; o < inputChannels; o++) matrix[o, order[o]] = 1.0;
            outputChannels = inputChannels; channelMask = ignoredMask;
            return true;
        }

        // OggPCM defaults 3- and 4-channel streams to first-order
        // pantophonic/periphonic Ambisonics (W,X,Y[,Z]). Render the horizontal
        // component to stereo; Z is not representable in a two-speaker output.
        if (inputChannels == 3 || inputChannels == 4)
        {
            const double q = 0.7071067811865476;
            matrix = new double[2, inputChannels];
            matrix[0, 0] = 1.0; matrix[1, 0] = 1.0; // W -> center -> L/R
            matrix[0, 1] = q;   matrix[1, 1] = q;   // X
            matrix[0, 2] = q;   matrix[1, 2] = -q;  // Y
            outputChannels = 2; channelMask = 0x0003;
            return true;
        }
        return false;
    }

    private static bool TryBuildOutputMatrix(List<byte[]> headers, int inputChannels,
        out double[,] matrix, out int outputChannels, out int channelMask, out string error)
    {
        matrix = null; outputChannels = 0; channelMask = 0; error = null;
        bool mappingPresent = false;
        for (int i = 0; i < headers.Count; i++)
        {
            byte[] h = headers[i];
            if (h == null || h.Length < 4) continue;
            uint id = BinaryRead.BE32(h, 0);
            if (id != 0 && id != 1) continue;
            mappingPresent = true;
            if (TryBuildMatrixHeader(h, inputChannels, out matrix, out outputChannels, out channelMask))
                return true;
        }
        if (mappingPresent)
        {
            error = "OggPCM contains channel mapping metadata, but none of its mapping alternatives can be rendered by this player";
            return false;
        }
        if (TryBuildDefaultMatrix(inputChannels, out matrix, out outputChannels, out channelMask))
            return true;
        error = "OggPCM has no supported default speaker layout for " + inputChannels + " channels";
        return false;
    }

    public static string Decode(string path, out byte[] pcm, out int channels, out int rate, out int channelMask)
    {
        pcm = null; channels = 0; rate = 0; channelMask = 0;
        LastMainHeader = null; LastCommentPacket = null; LastVendor = null; LastComments = new string[0]; LastExtraHeaders = new byte[0][]; LastCommentTrailingBytes = 0; LastHeaderSummary = null;
        try
        {
            using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 65536))
            using (MemoryStream output = new MemoryStream())
            {
                OggPacketReader ogg = new OggPacketReader(new BufferedStream(fs, 65536));
                byte[] h = ogg.NextPacket();
                if (h == null || h.Length < 28 || Encoding.ASCII.GetString(h, 0, 8) != "PCM     ")
                    return "missing or invalid OggPCM main header";
                LastMainHeader = (byte[])h.Clone();
                int major = BinaryRead.BE16(h, 8), minor = BinaryRead.BE16(h, 10);
                if (major != 0) return "unsupported OggPCM major version " + major;
                uint fmt = BinaryRead.BE32(h, 12), hz = BinaryRead.BE32(h, 16);
                int significant = h[20], ch = h[21];
                int maxFrames = BinaryRead.BE16(h, 22);
                uint extraHeaders = BinaryRead.BE32(h, 24);
                if (ch < 1 || ch > 8) return "OggPCM playback supports 1 to 8 channels; stream declares " + ch;
                if (hz < 1000 || hz > 384000) return "invalid OggPCM sample rate";
                int bytesPerSample;
                switch (fmt)
                {
                    case 0x00: case 0x01: case 0x10: case 0x11: bytesPerSample = 1; break;
                    case 0x02: case 0x03: bytesPerSample = 2; break;
                    case 0x04: case 0x05: bytesPerSample = 3; break;
                    case 0x06: case 0x07: case 0x20: case 0x21: bytesPerSample = 4; break;
                    case 0x22: case 0x23: bytesPerSample = 8; break;
                    default: return "unsupported OggPCM format ID 0x" + fmt.ToString("X8");
                }
                int containerBits = bytesPerSample * 8;
                if (significant != 0 && (significant < 1 || significant > containerBits))
                    return "invalid OggPCM significant-bit count";
                byte[] comment = ogg.NextPacket();
                if (comment == null) return "missing OggPCM comment packet";
                ParseComments(comment);
                if (extraHeaders > 1024) return "OggPCM extra-header count is unreasonable";
                List<byte[]> extra = new List<byte[]>();
                List<string> descriptions = new List<string>();
                for (uint i = 0; i < extraHeaders; i++)
                {
                    byte[] eh = ogg.NextPacket();
                    if (eh == null) return "truncated OggPCM extra headers";
                    extra.Add((byte[])eh.Clone());
                    descriptions.Add(DescribeExtraHeader(eh, (int)i, ch));
                }
                LastExtraHeaders = extra.ToArray();
                double[,] channelMatrix;
                int outputChannels;
                string mappingError;
                if (!TryBuildOutputMatrix(extra, ch, out channelMatrix, out outputChannels, out channelMask, out mappingError))
                    return mappingError;
                LastHeaderSummary = "OggPCM v" + major + "." + minor + "; " + ch +
                    " input channel(s), " + outputChannels + " output channel(s); speaker mask 0x" + channelMask.ToString("X") + "; " + hz +
                    " Hz; format 0x" + fmt.ToString("X8") + "; " + (significant == 0 ? containerBits : significant) +
                    " significant bit(s); max frames/packet " + (maxFrames == 0 ? 65536 : maxFrames) +
                    "; vendor: " + (LastVendor ?? "") + "; comments: " + LastComments.Length;
                if (LastCommentTrailingBytes != 0) LastHeaderSummary += "; comment packet has " + LastCommentTrailingBytes + " trailing byte(s)";
                if (descriptions.Count != 0) LastHeaderSummary += "; " + String.Join("; ", descriptions.ToArray());

                int frameBytes = checked(ch * bytesPerSample);
                byte[] packet;
                long totalFrames = 0;
                while ((packet = ogg.NextPacket()) != null)
                {
                    if (packet.Length % frameBytes != 0)
                        return "OggPCM data packet contains an incomplete interleaved frame (" + packet.Length + " byte(s), frame size " + frameBytes + ")";
                    int frames = packet.Length / frameBytes;
                    int packetLimit = maxFrames == 0 ? 65536 : maxFrames;
                    if (frames > packetLimit)
                        return "OggPCM data packet exceeds the declared maximum of " + packetLimit + " frame(s)";
                    if (frames == 0) continue;
                    if (output.Length + (long)frames * outputChannels * 2 > Int32.MaxValue)
                        return "decoded OggPCM audio is too large for in-memory playback";
                    byte[] converted = new byte[frames * outputChannels * 2];
                    short[] inputFrame = new short[ch];
                    for (int frame = 0; frame < frames; frame++)
                    {
                        for (int inputChannel = 0; inputChannel < ch; inputChannel++)
                        {
                            int src = checked((frame * ch + inputChannel) * bytesPerSample);
                            inputFrame[inputChannel] = ConvertSample(packet, src, fmt, significant, containerBits);
                        }
                        for (int outputChannel = 0; outputChannel < outputChannels; outputChannel++)
                        {
                            double mixed = 0.0;
                            for (int inputChannel = 0; inputChannel < ch; inputChannel++)
                                mixed += inputFrame[inputChannel] * channelMatrix[outputChannel, inputChannel];
                            int value = (int)Math.Round(mixed);
                            if (value > 32767) value = 32767; else if (value < -32768) value = -32768;
                            int dst = checked((frame * outputChannels + outputChannel) * 2);
                            converted[dst] = (byte)(value & 255);
                            converted[dst + 1] = (byte)((value >> 8) & 255);
                        }
                    }
                    output.Write(converted, 0, converted.Length);
                    totalFrames += frames;
                }
                long keepFrames = ogg.EosGranule >= 0 ? Math.Min(totalFrames, ogg.EosGranule) : totalFrames;
                long keepBytes = checked(keepFrames * outputChannels * 2);
                if (keepBytes <= 0) return "OggPCM stream contains no audio samples";
                output.SetLength(keepBytes);
                pcm = output.ToArray(); channels = outputChannels; rate = (int)hz;
                return null;
            }
        }
        catch (Exception ex) { pcm = null; channels = 0; rate = 0; channelMask = 0; return "OggPCM: " + ex.Message; }
    }
    private static short ConvertSample(byte[] b, int o, uint fmt, int significant, int containerBits)
    {
        if (fmt == 0x10) return MuLawToPcm(b[o]);
        if (fmt == 0x11) return ALawToPcm(b[o]);
        if (fmt == 0x20 || fmt == 0x21)
        {
            byte[] t = new byte[4];
            if (fmt == 0x20) Buffer.BlockCopy(b, o, t, 0, 4);
            else { t[0] = b[o+3]; t[1] = b[o+2]; t[2] = b[o+1]; t[3] = b[o]; }
            float f = BitConverter.ToSingle(t, 0);
            if (Single.IsNaN(f) || Single.IsInfinity(f)) f = 0;
            if (f > 1) f = 1; if (f < -1) f = -1;
			double scaled = f < 0 ? f * 32768.0 : f * 32767.0;
            return (short)Math.Max(-32768, Math.Min(32767, (int)Math.Round(scaled)));
        }
        if (fmt == 0x22 || fmt == 0x23)
        {
            byte[] t = new byte[8];
            for (int i = 0; i < 8; i++) t[i] = b[o + (fmt == 0x22 ? i : 7-i)];
            double d = BitConverter.ToDouble(t, 0);
            if (Double.IsNaN(d) || Double.IsInfinity(d)) d = 0;
            if (d > 1) d = 1; if (d < -1) d = -1;
			double scaled = d < 0 ? d * 32768.0 : d * 32767.0;
            return (short)Math.Max(-32768, Math.Min(32767, (int)Math.Round(scaled)));
        }
        long raw = 0;
        bool be = fmt == 0x03 || fmt == 0x05 || fmt == 0x07;
        int bytes = containerBits / 8;
        if (be) for (int i = 0; i < bytes; i++) raw = (raw << 8) | b[o+i];
        else for (int i = bytes - 1; i >= 0; i--) raw = (raw << 8) | b[o+i];
        int valid = significant == 0 ? containerBits : significant;
        if (fmt == 0x01)
        {
            if (valid < containerBits) raw >>= (containerBits - valid);
            raw -= (1L << (valid - 1));
        }
        else
        {
            if (bytes == 1) raw = (sbyte)(byte)raw;
            else if ((raw & (1L << (containerBits - 1))) != 0) raw -= (1L << containerBits);
            if (valid < containerBits) raw >>= (containerBits - valid);
        }
        if (valid > 16) raw >>= (valid - 16);
        else if (valid < 16) raw <<= (16 - valid);
        if (raw > 32767) raw = 32767; if (raw < -32768) raw = -32768;
        return (short)raw;
    }
    private static short MuLawToPcm(byte value)
    {
        int u = (~value) & 255;
        int t = ((u & 15) << 3) + 0x84;
        t <<= (u & 0x70) >> 4;
        return (short)(((u & 0x80) != 0) ? (0x84 - t) : (t - 0x84));
    }
    private static short ALawToPcm(byte value)
    {
        int a = value ^ 0x55;
        int t = (a & 15) << 4;
        int seg = (a & 0x70) >> 4;
        if (seg == 0) t += 8;
        else if (seg == 1) t += 0x108;
        else { t += 0x108; t <<= seg - 1; }
        return (short)(((a & 0x80) != 0) ? t : -t);
    }
}

public static class AudioDecoders
{
    // AIFF decoding returns 16-bit PCM in memory.
    public static string DecodeAiff(string inPath, out byte[] pcm, out int channels, out int sampleRate)
    {
        try { return AiffDecoder.Decode(inPath, out pcm, out channels, out sampleRate); }
        catch (Exception ex) { pcm = null; channels = 0; sampleRate = 0; return ex.Message; }
    }

    public static string DecodeCafPcm(string inPath, out byte[] pcm, out int channels, out int sampleRate, out int channelMask)
    {
        try { return CafPcmDecoder.Decode(inPath, out pcm, out channels, out sampleRate, out channelMask); }
        catch (Exception ex) { pcm = null; channels = 0; sampleRate = 0; channelMask = 0; return "CAF: " + ex.Message; }
    }

}

// Direct PCM playback for OGG Vorbis/PCM, OPUS (via the Windows Opus decoder), supported AIFF/AIFF-C files, and IEEE-float WAVs.
// Audio is decoded or converted in memory and submitted to Windows waveOut.
public static class DirectPcmAudioEngine
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Ansi)]
    private struct WaveFormat { public ushort wFormatTag, nChannels; public uint nSamplesPerSec, nAvgBytesPerSec; public ushort nBlockAlign, wBitsPerSample, cbSize; }
	[StructLayout(LayoutKind.Sequential, Pack = 2)]
    private struct WaveFormatExt
    {
        public ushort wFormatTag, nChannels; public uint nSamplesPerSec, nAvgBytesPerSec;
        public ushort nBlockAlign, wBitsPerSample, cbSize, wValidBitsPerSample;
        public uint dwChannelMask; public Guid SubFormat;
    }
    [StructLayout(LayoutKind.Sequential)]
    private struct WaveHeader { public IntPtr lpData; public uint dwBufferLength, dwBytesRecorded; public UIntPtr dwUser; public uint dwFlags, dwLoops; public IntPtr lpNext; public UIntPtr reserved; }
    [StructLayout(LayoutKind.Sequential)]
    private struct MmTime { public uint wType; public uint u; public uint u2; }
    [DllImport("winmm.dll")] private static extern uint waveOutOpen(out IntPtr h, uint device, ref WaveFormat fmt, IntPtr callback, IntPtr instance, uint flags);
	[DllImport("winmm.dll", EntryPoint = "waveOutOpen")] private static extern uint waveOutOpenExt(out IntPtr h, uint device, ref WaveFormatExt fmt, IntPtr callback, IntPtr instance, uint flags);
    [DllImport("winmm.dll")] private static extern uint waveOutPrepareHeader(IntPtr h, IntPtr header, uint size);
    [DllImport("winmm.dll")] private static extern uint waveOutUnprepareHeader(IntPtr h, IntPtr header, uint size);
    [DllImport("winmm.dll")] private static extern uint waveOutWrite(IntPtr h, IntPtr header, uint size);
    [DllImport("winmm.dll")] private static extern uint waveOutPause(IntPtr h);
    [DllImport("winmm.dll")] private static extern uint waveOutRestart(IntPtr h);
    [DllImport("winmm.dll")] private static extern uint waveOutReset(IntPtr h);
    [DllImport("winmm.dll")] private static extern uint waveOutClose(IntPtr h);
    [DllImport("winmm.dll")] private static extern uint waveOutGetPosition(IntPtr h, ref MmTime time, uint size);
    [DllImport("winmm.dll")] private static extern uint waveOutSetVolume(IntPtr h, uint volume);
    private static IntPtr device = IntPtr.Zero, headerPtr = IntPtr.Zero;
    private static GCHandle pcmPin;
    private static byte[] pcm;
    private static int channels, rate, blockAlign, startByte;
    private static bool opened, paused;
    private static readonly int HeaderSize = Marshal.SizeOf(typeof(WaveHeader));
	private static readonly Guid PcmSubFormat = new Guid("00000001-0000-0010-8000-00aa00389b71");
    // Describes what the last ALAC open actually sent to the device, e.g. "24-bit / 48000 Hz / 2 ch (bit-exact)".
    public static string FormatNote = null;
    private static void Check(uint result, string operation) { if (result != 0) throw new InvalidOperationException(operation + " failed (MMRESULT " + result + ")"); }
    private static void Submit(int byteOffset)
    {
        startByte = Math.Max(0, Math.Min(byteOffset, pcm.Length)); startByte -= startByte % blockAlign;
        WaveHeader wh = new WaveHeader(); wh.lpData = IntPtr.Add(pcmPin.AddrOfPinnedObject(), startByte); wh.dwBufferLength = (uint)(pcm.Length - startByte);
        Marshal.StructureToPtr(wh, headerPtr, false);
        Check(waveOutPrepareHeader(device, headerPtr, (uint)HeaderSize), "waveOutPrepareHeader");
        Check(waveOutWrite(device, headerPtr, (uint)HeaderSize), "waveOutWrite"); paused = false;
    }
    private static void OpenPcm(byte[] data, int ch, int hz) { OpenPcm(data, ch, hz, 16, 0); }
    private static void OpenPcm(byte[] data, int ch, int hz, int bits, int channelMask)
    {
        Close();
        if (data == null || data.Length == 0) throw new InvalidOperationException("Decoder returned no PCM samples");
        //if (ch < 1 || ch > 2 || hz < 1) throw new InvalidOperationException("Unsupported PCM channel count or sample rate");
		if (ch < 1 || ch > 8 || hz < 1 || (bits != 16 && bits != 24 && bits != 32)) throw new InvalidOperationException("Unsupported PCM channel count, bit depth or sample rate");
        pcm = data; channels = ch; rate = hz; blockAlign = channels * (bits / 8); startByte = 0;
        pcmPin = GCHandle.Alloc(pcm, GCHandleType.Pinned);
		try
		{
			uint rc;
			if (bits == 16 && ch <=2)
			{
				WaveFormat fmt = new WaveFormat(); fmt.wFormatTag = 1; fmt.nChannels = (ushort)channels; fmt.nSamplesPerSec = (uint)rate; fmt.wBitsPerSample = 16; fmt.nBlockAlign = (ushort)blockAlign; fmt.nAvgBytesPerSec = (uint)(rate * blockAlign); fmt.cbSize = 0;
				rc = waveOutOpen(out device, 0xFFFFFFFF, ref fmt, IntPtr.Zero, IntPtr.Zero, 0);
            }
            else
            {
                WaveFormatExt fx = new WaveFormatExt(); fx.wFormatTag = 0xFFFE; fx.nChannels = (ushort)channels; fx.nSamplesPerSec = (uint)rate; fx.wBitsPerSample = (ushort)bits; fx.nBlockAlign = (ushort)blockAlign; fx.nAvgBytesPerSec = (uint)(rate * blockAlign);
                fx.cbSize = 22; fx.wValidBitsPerSample = (ushort)bits; fx.dwChannelMask = (uint)channelMask; fx.SubFormat = PcmSubFormat;
                rc = waveOutOpenExt(out device, 0xFFFFFFFF, ref fx, IntPtr.Zero, IntPtr.Zero, 0);
            }
            Check(rc, "waveOutOpen"); opened = true; headerPtr = Marshal.AllocHGlobal(HeaderSize); Submit(0);
        }		
		catch { Close(); throw; }
    }
    public static bool IsOggPcm(string path) { return OggPcmDecoder.IsOggPcm(path); }
    public static string GetOggPcmMetadata()
    {
        StringBuilder b = new StringBuilder();
        if (!String.IsNullOrEmpty(OggPcmDecoder.LastHeaderSummary)) b.Append(OggPcmDecoder.LastHeaderSummary);
        if (!String.IsNullOrEmpty(OggPcmDecoder.LastVendor)) b.Append("\nVendor: ").Append(OggPcmDecoder.LastVendor);
        string[] comments = OggPcmDecoder.LastComments;
        for (int i = 0; comments != null && i < comments.Length; i++) b.Append("\n").Append(comments[i]);
        return b.ToString();
    }
    public static byte[] GetOggPcmMainHeader() { return OggPcmDecoder.LastMainHeader == null ? null : (byte[])OggPcmDecoder.LastMainHeader.Clone(); }
    public static byte[] GetOggPcmCommentPacket() { return OggPcmDecoder.LastCommentPacket == null ? null : (byte[])OggPcmDecoder.LastCommentPacket.Clone(); }
    public static byte[][] GetOggPcmExtraHeaders()
    {
        byte[][] source = OggPcmDecoder.LastExtraHeaders;
        byte[][] copy = new byte[source == null ? 0 : source.Length][];
        for (int i = 0; i < copy.Length; i++) copy[i] = (byte[])source[i].Clone();
        return copy;
    }
    public static void OpenOggPcm(string path)
    {
        byte[] data; int ch, hz, channelMask;
        string error = OggPcmDecoder.Decode(path, out data, out ch, out hz, out channelMask);
        if (error != null) throw new InvalidOperationException(error);
        OpenPcm(data, ch, hz, 16, channelMask);
    }
    public static void Open(string path)
    {
        byte[] data; int ch, hz, mask;
        string error = VorbisDecoder.Decode(path, out data, out ch, out hz, out mask);
        if (error != null) throw new InvalidOperationException("Vorbis decoder: " + error);
        OpenPcm(data, ch, hz, 16, mask);
    }
    // True when the Ogg file's first packet is an OpusHead (an Opus stream stored in a .ogg file).
    public static bool IsOggOpus(string path)
    {
        try
        {
            using (FileStream fin = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 4096))
            {
                OggPacketReader ogg = new OggPacketReader(new BufferedStream(fin, 4096));
                byte[] p = ogg.NextPacket();
                return p != null && p.Length >= 8 && Encoding.ASCII.GetString(p, 0, 8) == "OpusHead";
            }
        }
        catch (Exception) { return false; }
    }
    public static void OpenOpus(string path)
    {
        byte[] data; int ch, hz, mask;
        FormatNote = null;
        string error = OpusMftDecoder.Decode(path, out data, out ch, out hz, out mask);
        if (error != null) throw new InvalidOperationException(error);
        try { OpenPcm(data, ch, hz, 16, mask); }
        catch (Exception)
        {
            if (ch <= 2) throw;
            Close();
            OpenPcm(OpusMftDecoder.DownmixToStereo(data, ch, mask,
                OpusMftDecoder.DownmixCenterGain,
                OpusMftDecoder.DownmixSurroundGain,
                OpusMftDecoder.DownmixBackCenterGain,
                OpusMftDecoder.DownmixLfeGain,
                OpusMftDecoder.DownmixOutputGain), 2, hz, 16, 0);
            FormatNote = "device rejected " + ch + " channels; downmixed to stereo";
        }
    }
    public static void OpenAiff(string path)
    {
        byte[] data; int ch, hz;
        string error = AudioDecoders.DecodeAiff(path, out data, out ch, out hz);
        if (error != null) throw new InvalidOperationException("AIFF decoder: " + error);
        OpenPcm(data, ch, hz);
    }
    public static void OpenCafPcm(string path)
    {
        byte[] data; int ch, hz, mask;
        string error = AudioDecoders.DecodeCafPcm(path, out data, out ch, out hz, out mask);
        if (error != null) throw new InvalidOperationException(error);
        OpenPcm(data, ch, hz, 16, mask);
    }
    public static bool OpenWavFloat(string path)
    {
        byte[] data; int ch, hz;
        if (!WavFloatConverter.TryDecodeToPcm(path, out data, out ch, out hz)) return false;
        OpenPcm(data, ch, hz);
        return true;
    }
    public static bool IsCafAac(string path)
    {
        return CafAacDemux.IsCafAac(path);
    }
    // Remuxes AAC-in-CAF to ADTS; returns null on success or an error message.
    public static string CafAacToAdts(string path, string outPath)
    {
        return CafAacDemux.ExtractAdts(path, outPath);
    }
    public static bool IsAlacFile(string path)
    {
        return AlacDecoder.IsAlacContainer(path);
    }
    public static bool OpenAlac(string path)
    {
        byte[] data; int ch, hz, bits, mask;
        FormatNote = null;
        string error = AlacDecoder.DecodeNative(path, out data, out ch, out hz, out bits, out mask);
        if (error != null)
        {
            if (error == "NOT_ALAC") return false;
            throw new InvalidOperationException("ALAC decoder: " + error);
        }
        try
        {
            OpenPcm(data, ch, hz, bits, mask);
            FormatNote = bits + "-bit / " + hz + " Hz / " + ch + " ch (bit-exact)";
            return true;
        }
        catch (Exception)
        {
            if (bits == 16 && ch <= 2) throw;
            data = null;
            error = AlacDecoder.Decode(path, out data, out ch, out hz);
            if (error != null) throw new InvalidOperationException("ALAC decoder: " + error);
            OpenPcm(data, ch, hz);
            FormatNote = "device rejected the exact format; playing 16-bit / " + hz + " Hz / " + ch + " ch (NOT bit-exact)";
            return true;
        }
    }
    public static void Play() { if (opened && paused) { Check(waveOutRestart(device), "waveOutRestart"); paused = false; } }
    public static void Pause() { if (opened && !paused) { Check(waveOutPause(device), "waveOutPause"); paused = true; } }
    public static void Stop() { if (opened) { waveOutReset(device); paused = true; } }
    public static void Close()
    {
        if (opened) { try { waveOutReset(device); } catch { } try { waveOutUnprepareHeader(device, headerPtr, (uint)HeaderSize); } catch { } try { waveOutClose(device); } catch { } }
        opened = false; paused = false; device = IntPtr.Zero;
        if (headerPtr != IntPtr.Zero) { Marshal.FreeHGlobal(headerPtr); headerPtr = IntPtr.Zero; }
        if (pcmPin.IsAllocated) pcmPin.Free(); pcm = null;
    }
    public static long GetDurationMilliseconds() { return pcm == null || rate == 0 ? 0 : (long)pcm.Length * 1000L / ((long)rate * blockAlign); }
    public static long GetPositionMilliseconds()
    {
        if (!opened) return 0; MmTime t = new MmTime(); t.wType = 4; Check(waveOutGetPosition(device, ref t, (uint)Marshal.SizeOf(typeof(MmTime))), "waveOutGetPosition");
        long bytes = Math.Min((long)pcm.Length, (long)startByte + t.u); return bytes * 1000L / ((long)rate * blockAlign);
    }
    public static void SetPositionMilliseconds(long ms)
    {
        if (!opened) return; bool wasPaused = paused; long frame = Math.Max(0, Math.Min((long)pcm.Length / blockAlign, ms * rate / 1000L));
        Check(waveOutReset(device), "waveOutReset"); try { waveOutUnprepareHeader(device, headerPtr, (uint)HeaderSize); } catch { }
        if (frame >= (long)pcm.Length / blockAlign) { startByte = pcm.Length; paused = false; return; }
        Submit((int)(frame * blockAlign)); if (wasPaused) Pause();
    }
    public static bool SetVolume(int percent)
    {
        if (!opened) return true; uint v = (uint)(Math.Max(0, Math.Min(100, percent)) * 0xFFFF / 100); uint packed = v | (v << 16); return waveOutSetVolume(device, packed) == 0;
    }
    // Match the MFPlay state values consumed by the existing queue controller.
    public static int GetState() { if (!opened) return 0; if (GetPositionMilliseconds() >= GetDurationMilliseconds()) return 1; if (paused) return 3; return 2; }
}

internal static class AiffDecoder
{
    [StructLayout(LayoutKind.Explicit)] private struct FloatBits { [FieldOffset(0)] public int I; [FieldOffset(0)] public float F; }
    [StructLayout(LayoutKind.Explicit)] private struct DoubleBits { [FieldOffset(0)] public long I; [FieldOffset(0)] public double D; }
    // The AIFF-C spec requires an FVER chunk (version 0xA2805140). An unsupported version is always rejected;
    // set this to true to also reject AIFF-C files that omit FVER (some real-world writers do).
    private const bool RequireFver = false;
    private static float ReadFloat32(byte[] b, int o, bool little)
    {
        uint bits = 0;
        if (little) { for (int j = 3; j >= 0; j--) bits = (bits << 8) | b[o + j]; }
        else { for (int j = 0; j < 4; j++) bits = (bits << 8) | b[o + j]; }
        FloatBits value = new FloatBits(); value.I = unchecked((int)bits); return value.F;
    }
    private static double ReadFloat64(byte[] b, int o, bool little)
    {
        ulong bits = 0;
        if (little) { for (int j = 7; j >= 0; j--) bits = (bits << 8) | b[o + j]; }
        else { for (int j = 0; j < 8; j++) bits = (bits << 8) | b[o + j]; }
        DoubleBits value = new DoubleBits(); value.I = unchecked((long)bits); return value.D;
    }
            private static int LE16(byte[] b, int o) { return b[o] | (b[o + 1] << 8); }
    private static short Clamp16(int v) { return (short)(v < -32768 ? -32768 : (v > 32767 ? 32767 : v)); }
    private static void Put16(byte[] dst, int index, short value)
    {
        dst[index] = (byte)(value & 255); dst[index + 1] = (byte)((value >> 8) & 255);
    }
    private static short DecodeMuLaw(byte value)
    {
        int u = (~value) & 255; int t = ((u & 15) << 3) + 132; t <<= (u >> 4) & 7;
        return (short)(((u & 128) != 0) ? (132 - t) : (t - 132));
    }
    private static short DecodeALaw(byte value)
    {
        int a = value ^ 0x55; int t = (a & 15) << 4; int seg = (a & 0x70) >> 4;
        if (seg == 0) t += 8; else if (seg == 1) t += 0x108; else { t += 0x108; t <<= seg - 1; }
        return (short)(((a & 0x80) != 0) ? t : -t);
    }
    private static readonly int[] ImaStepTable = { 7,8,9,10,11,12,13,14,16,17,19,21,23,25,28,31,34,37,41,45,50,55,60,66,73,80,88,97,107,118,130,143,157,173,190,209,230,253,279,307,337,371,408,449,494,544,598,658,724,796,876,963,1060,1166,1282,1411,1552,1707,1878,2066,2272,2499,2749,3024,3327,3660,4026,4428,4871,5358,5894,6484,7132,7845,8630,9493,10442,11487,12635,13899,15289,16818,18500,20350,22385,24623,27086,29794,32767 };
    private static readonly int[] ImaIndexTable = { -1,-1,-1,-1,2,4,6,8,-1,-1,-1,-1,2,4,6,8 };
    private static int ImaNibble(int nibble, ref int predictor, ref int index)
    {
        int step = ImaStepTable[index]; int diff = step >> 3;
        if ((nibble & 1) != 0) diff += step >> 2;
        if ((nibble & 2) != 0) diff += step >> 1;
        if ((nibble & 4) != 0) diff += step;
        predictor += ((nibble & 8) != 0) ? -diff : diff;
        if (predictor < -32768) predictor = -32768; else if (predictor > 32767) predictor = 32767;
        index += ImaIndexTable[nibble & 15]; if (index < 0) index = 0; else if (index > 88) index = 88;
        return predictor;
    }
    // QuickTime IMA4: every packet is 34 bytes per channel and holds 64 frames. The first two bytes are a
    // big-endian header (9-bit predictor in the top bits, 7-bit step index), followed by 32 bytes of nibbles.
    // QuickTime packs the FIRST sample of each byte in the LOW nibble and the second in the HIGH nibble.
    // Channels are interleaved packet by packet. Truncated data decodes as far as it goes.
    private static string DecodeIma4(byte[] f, int dataOff, int dataLen, int channels, long frames, out byte[] pcm)
    {
        pcm = null;
        const int packetBytes = 34, packetFrames = 64;
        long packetsAvailable = dataLen / ((long)packetBytes * channels);
        if (packetsAvailable < 1) return "truncated AIFF-C ima4 packet data";
        // Apple-written ima4 files store the number of 34-byte PACKETS in COMM; other writers store the number of
        // sample frames. A packet count can never exceed the packets actually present, a sample count always does.
        if (frames == 0) frames = packetsAvailable * packetFrames;   // header never updated: use the data present
        else if (frames <= packetsAvailable) frames *= packetFrames;
        long packetsWanted = (frames + packetFrames - 1) / packetFrames;
        long packetsPerChannel = Math.Min(packetsWanted, packetsAvailable);
        long decodableFrames = Math.Min(frames, packetsPerChannel * packetFrames);
        long outputLength = decodableFrames * channels * 2;
        if (outputLength <= 0 || outputLength > Int32.MaxValue) return "AIFF-C PCM data is empty or too large for in-memory playback";
        pcm = new byte[(int)outputLength];
        int outFrame = 0;
        for (long packet = 0; packet < packetsPerChannel; packet++)
        {
            int thisFrames = (int)Math.Min(packetFrames, decodableFrames - outFrame);
            for (int ch = 0; ch < channels; ch++)
            {
                int packetOffset = dataOff + (int)((packet * channels + ch) * packetBytes);
                int header = BinaryRead.BE16(f, packetOffset); int predictor = (short)(header & 0xFF80); int index = header & 0x7F;
                if (index > 88) index = 88;
                for (int j = 0; j < thisFrames; j++)
                {
                    int packed = f[packetOffset + 2 + (j >> 1)];
                    int nibble = ((j & 1) == 0) ? (packed & 15) : (packed >> 4);
                    short sample = (short)ImaNibble(nibble, ref predictor, ref index);
                    Put16(pcm, ((outFrame + j) * channels + ch) * 2, sample);
                }
            }
            outFrame += thisFrames;
        }
        return null;
    }

    // Decodes a run of QuickTime IMA4 packets (34 bytes per channel, 64 frames each) that starts at offset 0 of data.
    internal static string DecodeIma4Packets(byte[] data, int channels, out byte[] pcm)
    {
        string err = DecodeIma4(data, 0, data.Length, channels, 0, out pcm);
        return err == null ? null : err.Replace("AIFF-C", "CAF");
    }

    public static string Decode(string inPath, out byte[] pcm, out int channels, out int sampleRate)
    {
        pcm = null; channels = 0; sampleRate = 0;
        byte[] f = File.ReadAllBytes(inPath);
        if (f.Length < 12 || Encoding.ASCII.GetString(f, 0, 4) != "FORM") return "not an AIFF/AIFF-C file";
        string form = Encoding.ASCII.GetString(f, 8, 4);
        bool aifc = form == "AIFC";
        if (!aifc && form != "AIFF") return "not an AIFF/AIFF-C file";
        uint formLength = BinaryRead.BE32(f, 4);
        if (formLength < 4 || (long)formLength + 8 > f.Length) return "invalid or truncated AIFF FORM length";
        int formEnd = (int)(formLength + 8);
        int bits = 0, dataOff = -1, dataLen = 0;
        long frames = -1; double rate = 0; bool littleEndian = false;
        string compression = "NONE"; bool commFound = false; bool fverFound = false;
        int pos = 12;
        while (pos + 8 <= formEnd)
        {
            string id = Encoding.ASCII.GetString(f, pos, 4);
            uint chunkLength = BinaryRead.BE32(f, pos + 4);
            if (chunkLength > Int32.MaxValue) return "AIFF chunk is too large";
            int len = (int)chunkLength; int body = pos + 8;
            if (body > formEnd || len > formEnd - body) return "truncated AIFF chunk";
            if (id == "COMM")
            {
                if (len < (aifc ? 23 : 18)) return "invalid AIFF COMM chunk";
                channels = BinaryRead.BE16(f, body); frames = BinaryRead.BE32(f, body + 2); bits = BinaryRead.BE16(f, body + 6);
                int exp = BinaryRead.BE16(f, body + 8); ulong mant = ((ulong)BinaryRead.BE32(f, body + 10) << 32) | BinaryRead.BE32(f, body + 14);
                if ((exp & 0x7FFF) == 0 || mant == 0) return "invalid AIFF sample rate";
                bool negative = (exp & 0x8000) != 0; int unbiased = (exp & 0x7FFF) - 16383;
                rate = mant * Math.Pow(2.0, unbiased - 63); if (negative) rate = -rate;
                if (aifc)
                {
                    compression = Encoding.ASCII.GetString(f, body + 18, 4);
                    // compressionName is a Pascal string (length byte + text) that must fit inside the chunk.
                    int nameLen = f[body + 22];
                    if (23 + nameLen > len) return "invalid AIFF-C COMM compression name";
                }
                commFound = true;
            }
            else if (id == "FVER")
            {
                if (!aifc) { /* FVER is only defined for AIFF-C; ignore it elsewhere */ }
                else
                {
                    if (len != 4) return "invalid AIFF-C FVER chunk";
                    if (BinaryRead.BE32(f, body) != 0xA2805140u) return "unsupported AIFF-C format version";
                    fverFound = true;
                }
            }
            else if (id == "SSND")
            {
                if (len < 8) return "invalid AIFF SSND chunk";
                uint offset = BinaryRead.BE32(f, body);
                if (offset > (uint)(len - 8)) return "invalid AIFF sound-data offset";
                dataOff = body + 8 + (int)offset; dataLen = len - 8 - (int)offset;
            }
            long next = (long)body + len + (len & 1);
            // The chunk body is already known to fit; tolerate a missing pad byte on the final chunk.
            if (next > formEnd) next = formEnd;
            pos = (int)next;
        }
        if (!commFound || dataOff < 0) return "AIFF is missing COMM or SSND data";
        if (aifc && RequireFver && !fverFound) return "AIFF-C file is missing the required FVER chunk";
        if (channels < 1 || channels > 2 || frames < 0 || rate < 1 || rate > 384000) return "unsupported AIFF layout (requires mono/stereo and a valid sample rate)";
        sampleRate = (int)Math.Round(rate);
        if (sampleRate < 1) return "invalid AIFF sample rate";
        if (compression == "ima4") return DecodeIma4(f, dataOff, dataLen, channels, frames, out pcm);

        // Compression identifiers. Float: fl32/FL32/fl64/FL64 are ALL big-endian (the case only differs by writer).
        bool isFloat = compression == "fl32" || compression == "FL32" || compression == "fl64" || compression == "FL64";
        bool isMuLaw = compression == "ulaw" || compression == "ULAW";
        bool isALaw = compression == "alaw" || compression == "ALAW";
        bool isUnsigned8 = compression == "raw ";            // offset-binary unsigned 8-bit PCM
        bool isIn24 = compression == "in24" || compression == "42ni";   // 24-bit integer PCM (big / little endian)
        bool isIn32 = compression == "in32" || compression == "23ni";   // 32-bit integer PCM (big / little endian)
        bool isIntPcm = compression == "NONE" || compression == "twos" || compression == "sowt" || isUnsigned8 || isIn24 || isIn32;
        // Little-endian integer PCM: sowt, plus the byte-swapped identifiers 42ni (in24) and 23ni (in32).
        if (compression == "sowt" || compression == "42ni" || compression == "23ni") littleEndian = true;
        if (!isIntPcm && !isFloat && !isMuLaw && !isALaw)
            return "AIFF-C compression type '" + compression + "' is not supported";
        if (isMuLaw || isALaw || isUnsigned8) bits = 8;
        if (isIn24) bits = 24;
        if (isIn32) bits = 32;
        if (isFloat) bits = compression.EndsWith("64") ? 64 : 32;
        if (!isFloat && (bits < 1 || bits > 32))
            return "unsupported AIFF sample format (integer PCM: 1-32 bits; float: 32/64-bit)";
        // AIFF stores each sample left-justified in a whole number of bytes, so e.g. 12-bit samples use
        // 2 bytes and 20-bit samples use 3 bytes, with the unused low bits zero.
        int bytesPerSample = (bits + 7) / 8;
        int containerBits = bytesPerSample * 8;
        long availableFrames = dataLen / (long)(bytesPerSample * channels);
        if (frames == 0) frames = availableFrames;   // COMM frame count was never updated: derive from SSND
        long frameCount = Math.Min(frames, availableFrames);
        long outputBytes = frameCount * channels * 2;
        if (outputBytes <= 0 || outputBytes > Int32.MaxValue) return "AIFF PCM data is empty or too large for in-memory playback";
        pcm = new byte[(int)outputBytes];
        int samples = (int)(frameCount * channels);
        for (int i = 0; i < samples; i++)
        {
            int o = dataOff + i * bytesPerSample; short value;
            if (isMuLaw) value = DecodeMuLaw(f[o]);
            else if (isALaw) value = DecodeALaw(f[o]);
            else if (isFloat)
            {
                double v;
                if (bits == 32) v = ReadFloat32(f, o, false);
                else v = ReadFloat64(f, o, false);
                if (Double.IsNaN(v)) v = 0; else if (v > 1.0) v = 1.0; else if (v < -1.0) v = -1.0;
                value = Clamp16((int)Math.Round(v < 0 ? v * 32768.0 : v * 32767.0));
            }
            else if (isUnsigned8)
            {
                value = Clamp16((f[o] - 128) << 8);
            }
            else
            {
                long raw = 0;
                if (littleEndian) { for (int j = bytesPerSample - 1; j >= 0; j--) raw = (raw << 8) | f[o + j]; }
                else { for (int j = 0; j < bytesPerSample; j++) raw = (raw << 8) | f[o + j]; }
                int shift = 64 - containerBits; long sv = (raw << shift) >> shift;       // sign-extend the whole container
                if (bits < containerBits) sv &= ~((1L << (containerBits - bits)) - 1);   // ignore the padding bits
                if (containerBits > 16) { int down = containerBits - 16; sv = (sv + (1L << (down - 1))) >> down; }   // round to 16-bit
                else sv <<= (16 - containerBits);
                value = Clamp16((int)sv);
            }
            Put16(pcm, i * 2, value);
        }
        return null;
    }
}
internal class VorbisException : Exception
{
    public VorbisException(string m) : base(m) { }
}

internal class VBitReader
{
    private byte[] data; private int pos; private int bit;
    public bool Eop;
    public VBitReader(byte[] d) { data = d; }
    public uint Read(int n)
    {
        uint r = 0; int got = 0;
        while (got < n)
        {
            if (pos >= data.Length) { Eop = true; return r; }
            int take = Math.Min(8 - bit, n - got);
            uint v = ((uint)data[pos] >> bit) & ((1u << take) - 1);
            r |= v << got;
            got += take; bit += take;
            if (bit == 8) { bit = 0; pos++; }
        }
        return r;
    }
}

internal class OggPacketReader
{
    private Stream s; private bool serialSet; private uint serial; private bool finished;
    public long EosGranule = -1;
    private Queue<byte[]> queue = new Queue<byte[]>();
    private MemoryStream partial = new MemoryStream();
    public OggPacketReader(Stream st) { s = st; }

    public byte[] NextPacket()
    {
        while (queue.Count == 0) { if (!ReadPage()) return null; }
        return queue.Dequeue();
    }

    private bool ReadExact(byte[] b, int n)
    {
        int got = 0;
        while (got < n) { int r = s.Read(b, got, n - got); if (r <= 0) return false; got += r; }
        return true;
    }

    private bool ReadPage()
    {
        if (finished) return false;
        // find capture pattern "OggS"
        int state = 0;
        while (state < 4)
        {
            int c = s.ReadByte();
            if (c < 0) return false;
            if (c == "OggS"[state]) state++;
            else state = (c == 'O') ? 1 : 0;
        }
        byte[] h = new byte[23];
        if (!ReadExact(h, 23)) return false;
        int type = h[1];
        uint ser = (uint)(h[10] | h[11] << 8 | h[12] << 16 | h[13] << 24);
        int nseg = h[22];
        byte[] lace = new byte[nseg];
        if (!ReadExact(lace, nseg)) return false;
        int total = 0;
        for (int i = 0; i < nseg; i++) total += lace[i];
        byte[] body = new byte[total];
        if (!ReadExact(body, total)) return false;

        if (!serialSet) { serial = ser; serialSet = true; }
        else if (ser != serial) return true;   // ignore other logical streams

        if ((type & 1) == 0 && partial.Length > 0) partial.SetLength(0);
        int off = 0;
        for (int i = 0; i < nseg; i++)
        {
            partial.Write(body, off, lace[i]);
            off += lace[i];
            if (lace[i] < 255) { queue.Enqueue(partial.ToArray()); partial.SetLength(0); }
        }
        if ((type & 4) != 0)
        {
            finished = true;
            long g = BitConverter.ToInt64(h, 2);
            if (g >= 0) EosGranule = g;
        }
        return true;
    }
}


// ---- Native FLAC metadata sanitizing ----
// Validate native FLAC metadata, strip known optional blocks, preserve unknown blocks, and copy audio frames unchanged.
public static class FlacMetadataSanitizer
{
    private const ulong PlaceholderSample = 0xFFFFFFFFFFFFFFFFUL;

    private static bool ReadExact(Stream s, byte[] b, int count)
    {
        int p = 0;
        while (p < count)
        {
            int n = s.Read(b, p, count - p);
            if (n <= 0) return false;
            p += n;
        }
        return true;
    }
	
	private static bool IsApeSignature(byte[] b)
	{
		return b[0] == (byte)'A' && b[1] == (byte)'P' && b[2] == (byte)'E' && b[3] == (byte)'T' && b[4] == (byte)'A' && b[5] == (byte)'G' && b[6] == (byte)'E' && b[7] == (byte)'X';
	}
	
	private static long Le32(byte[] b, int p)
	{
		return (long)b[p] | ((long)b[p + 1] << 8) | ((long)b[p + 2] << 16) | ((long)b[p + 3] << 24); 
	}

    private static int Read24(byte[] b, int p)
    {
        return (b[p] << 16) | (b[p + 1] << 8) | b[p + 2];
    }

    private static void Write24(Stream s, int value)
    {
        s.WriteByte((byte)((value >> 16) & 255));
        s.WriteByte((byte)((value >> 8) & 255));
        s.WriteByte((byte)(value & 255));
    }

    private static bool ValidateStreamInfo(byte[] b, out int sampleRate, out int channels,
        out int bitsPerSample, out ulong totalSamples)
    {
        int minBlock = (b[0] << 8) | b[1];
        int maxBlock = (b[2] << 8) | b[3];
        int minFrame = (b[4] << 16) | (b[5] << 8) | b[6];
        int maxFrame = (b[7] << 16) | (b[8] << 8) | b[9];
        ulong packed = 0;
        for (int i = 10; i < 18; i++) packed = (packed << 8) | b[i];
        sampleRate = (int)((packed >> 44) & 0xFFFFF);
        channels = (int)((packed >> 41) & 7) + 1;
        bitsPerSample = (int)((packed >> 36) & 31) + 1;
        totalSamples = packed & 0xFFFFFFFFFUL;

        if (minBlock < 16 || maxBlock < minBlock) return false;
        if (minFrame != 0 && maxFrame != 0 && maxFrame < minFrame) return false;
        if (sampleRate < 1 || sampleRate > 1048575) return false;
        if (channels < 1 || channels > 8) return false;
        if (bitsPerSample < 4 || bitsPerSample > 32) return false;
        return true;
    }

    private static bool ReadUtf8Number(Stream s, bool variableBlockSize)
    {
        int first = s.ReadByte();
        if (first < 0) return false;
        if ((first & 0x80) == 0) return true;

        int count;
        ulong value;
        ulong minimum;
        if ((first & 0xE0) == 0xC0) { count = 1; value = (ulong)(first & 0x1F); minimum = 0x80UL; }
        else if ((first & 0xF0) == 0xE0) { count = 2; value = (ulong)(first & 0x0F); minimum = 0x800UL; }
        else if ((first & 0xF8) == 0xF0) { count = 3; value = (ulong)(first & 0x07); minimum = 0x10000UL; }
        else if ((first & 0xFC) == 0xF8) { count = 4; value = (ulong)(first & 0x03); minimum = 0x200000UL; }
        else if ((first & 0xFE) == 0xFC) { count = 5; value = (ulong)(first & 0x01); minimum = 0x4000000UL; }
        else if (first == 0xFE) { count = 6; value = 0; minimum = 0x80000000UL; }
        else return false;

        for (int i = 0; i < count; i++)
        {
            int c = s.ReadByte();
            if (c < 0 || (c & 0xC0) != 0x80) return false;
            value = (value << 6) | (byte)(c & 0x3F);
        }
        if (value < minimum || value > 0xFFFFFFFFFUL) return false;
        if (!variableBlockSize && value > 0x7FFFFFFFUL) return false;
        return true;
    }

    // Validate the first frame header only. The CRC byte is consumed but deliberately not checked.
    private static bool ValidateFirstFrame(Stream s, int sampleRate, int channels, int bitsPerSample, int minBlock, int maxBlock)
    {
        int a = s.ReadByte(), b = s.ReadByte(), c = s.ReadByte(), d = s.ReadByte();
        if (a < 0 || b < 0 || c < 0 || d < 0) return false;
        if (a != 0xFF || (b & 0xFC) != 0xF8 || (b & 0x02) != 0) return false;
        if ((d & 1) != 0) return false;

        int blockCode = (c >> 4) & 15;
        int rateCode = c & 15;
        int channelAssignment = (d >> 4) & 15;
        int sampleSizeCode = (d >> 1) & 7;
        if (blockCode == 0 || rateCode == 15 || channelAssignment > 10) return false;
        if (sampleSizeCode == 3) return false;
		if (!ReadUtf8Number(s, (b & 1) != 0)) return false;
        int blockSize;
        if (blockCode == 1) blockSize = 192;
        else if (blockCode >= 2 && blockCode <= 5) blockSize = 576 << (blockCode - 2);
		else if (blockCode == 6) { int x = s.ReadByte(); if (x < 0) return false; blockSize = x + 1; }
		else if (blockCode == 7) { int x = s.ReadByte(), y = s.ReadByte(); if (x < 0 || y < 0) return false; blockSize = ((x << 8) | y) + 1; }
		else blockSize = 256 << (blockCode - 8);
		
        
        int frameRate = sampleRate;
        switch (rateCode)
        {
            case 0: break;
            case 1: frameRate = 88200; break;
            case 2: frameRate = 176400; break;
            case 3: frameRate = 192000; break;
            case 4: frameRate = 8000; break;
            case 5: frameRate = 16000; break;
            case 6: frameRate = 22050; break;
            case 7: frameRate = 24000; break;
            case 8: frameRate = 32000; break;
            case 9: frameRate = 44100; break;
            case 10: frameRate = 48000; break;
            case 11: frameRate = 96000; break;
            case 12: frameRate = s.ReadByte() * 1000; break;
            case 13:
                { int x = s.ReadByte(), y = s.ReadByte(); if (x < 0 || y < 0) return false; frameRate = (x << 8) | y; break; }
            case 14:
                { int x = s.ReadByte(), y = s.ReadByte(); if (x < 0 || y < 0) return false; frameRate = ((x << 8) | y) * 10; break; }
        }
        if (frameRate != sampleRate) return false;
        if (blockSize < minBlock || blockSize > maxBlock) return false;
		if (channelAssignment <= 7 && channelAssignment + 1 != channels) return false;
		if (channelAssignment >= 8 && channels != 2) return false;
        int frameBits = bitsPerSample;
        switch (sampleSizeCode)
        {
            case 0: break;
            case 1: frameBits = 8; break;
            case 2: frameBits = 12; break;
            case 4: frameBits = 16; break;
            case 5: frameBits = 20; break;
            case 6: frameBits = 24; break;
			case 7: frameBits = 32; break;
        }
        if (frameBits != bitsPerSample) return false;

        return s.ReadByte() >= 0;
    }

	private static long GetAudioEnd(FileStream input)
	{
		long originalPosition = input.Position;
		long end = input.Length;

		// ID3v1
		if (end >= 128)
		{
			input.Position = end - 128;
			byte[] tag = new byte[3];

			if (ReadExact(input, tag, 3) &&
				tag[0] == (byte)'T' &&
				tag[1] == (byte)'A' &&
				tag[2] == (byte)'G')
			{
				end -= 128;
			}
		}

		// APEv2 footer (ID3v1 has already been stripped above).
		if (end >= 32)
		{
			input.Position = end - 32;
			byte[] f = new byte[32];

			if (ReadExact(input, f, 32) && IsApeSignature(f))
			{
				long version = Le32(f, 8);
				long size = Le32(f, 12);
				long itemCount = Le32(f, 16);
				long flags = Le32(f, 20);

				bool hasHeader = (flags & 0x80000000L) != 0;
				bool isHeader = (flags & 0x20000000L) != 0;

				// Footer must not be marked as a header or as having no footer.
				long expectedFooterFlags = hasHeader ? 0x80000000L : 0L;

				long total = size + (hasHeader ? 32 : 0);

				if (version == 2000 &&
					!isHeader &&
					(flags & 0xE0000000L) == expectedFooterFlags &&
					size >= 32 &&
					total <= end &&
					itemCount <= (size - 32) / 9)
				{
					bool ok = true;

					if (hasHeader)
					{
						byte[] h = new byte[32];
						input.Position = end - total;

						ok = ReadExact(input, h, 32) && IsApeSignature(h) && Le32(h, 8) == version && Le32(h, 12) == size && Le32(h, 16) == itemCount && (Le32(h, 20) & 0xE0000000L) == 0xA0000000L;
					}

					if (ok)
						end -= total;
				}
			}
		}

		// ID3v2.4 footer
		if (end >= 20)
		{
			input.Position = end - 10;
			byte[] footer = new byte[10];

			if (ReadExact(input, footer, 10) &&
				footer[0] == (byte)'3' &&
				footer[1] == (byte)'D' &&
				footer[2] == (byte)'I' &&
				footer[3] == 4 &&
				(footer[5] & 0x10) != 0 &&
				(footer[6] | footer[7] | footer[8] | footer[9]) < 128)
			{
				long body = ((long)footer[6] << 21) |
							((long)footer[7] << 14) |
							((long)footer[8] << 7) |
							footer[9];

				long total = body + 20;

				if (total <= end)
				{
					long start = end - total;
					input.Position = start;

					byte[] header = new byte[10];

					if (ReadExact(input, header, 10) &&
						header[0] == (byte)'I' &&
						header[1] == (byte)'D' &&
						header[2] == (byte)'3' &&
						header[3] == 4 &&
						header[4] == footer[4] &&
						header[5] == footer[5] &&
						(header[5] & 0x10) != 0 &&
						header[6] == footer[6] &&
						header[7] == footer[7] &&
						header[8] == footer[8] &&
						header[9] == footer[9])
					{
						end = start;
					}
				}
			}
		}

		input.Position = originalPosition;
		return end;
	}

    private static void CopyBytes(Stream input, Stream output, long count)
    {
        byte[] buffer = new byte[65536];
        while (count > 0)
        {
            int want = (int)Math.Min((long)buffer.Length, count);
            int n = input.Read(buffer, 0, want);
            if (n <= 0) throw new EndOfStreamException("FLAC metadata block is truncated");
            output.Write(buffer, 0, n);
            count -= n;
        }
    }

    public static string Prepare(string inputPath, string outputPath)
    {
        try
        {
            using (FileStream input = new FileStream(inputPath, FileMode.Open, FileAccess.Read, FileShare.Read))
            using (FileStream output = new FileStream(outputPath, FileMode.Create, FileAccess.ReadWrite, FileShare.None))
            {
				byte[] id3 = new byte[10];
				if (ReadExact(input, id3, 10) && id3[0] == (byte)'I' && id3[1] == (byte)'D' && id3[2] == (byte)'3' &&
					id3[3] != 0xFF && id3[4] != 0xFF && ((id3[6] | id3[7] | id3[8] | id3[9]) & 0x80) == 0)
				{
					long tagSize = ((long)id3[6] << 21) | ((long)id3[7] << 14) | ((long)id3[8] << 7) | id3[9];
					long skip = 10 + tagSize + (((id3[5] & 0x10) != 0) ? 10 : 0);
					if (skip > input.Length) return "FLAC leading ID3v2 tag exceeds the file length";
					input.Position = skip;
				}
				else input.Position = 0;
                byte[] magic = new byte[4];
                if (!ReadExact(input, magic, 4) || magic[0] != 0x66 || magic[1] != 0x4C || magic[2] != 0x61 || magic[3] != 0x43)
                    return "Not a native FLAC stream";

                byte[] firstHeader = new byte[4];
                if (!ReadExact(input, firstHeader, 4)) return "FLAC metadata header is incomplete";
                if ((firstHeader[0] & 0x7F) != 0 || Read24(firstHeader, 1) != 34)
                    return "FLAC is missing a valid STREAMINFO block";
                byte[] streamInfo = new byte[34];
                if (!ReadExact(input, streamInfo, 34)) return "FLAC STREAMINFO block is incomplete";

                int sampleRate, channels, bitsPerSample;
                int minBlock = (streamInfo[0] << 8) | streamInfo[1];
                int maxBlock = (streamInfo[2] << 8) | streamInfo[3];
                ulong totalSamples;
                if (!ValidateStreamInfo(streamInfo, out sampleRate, out channels, out bitsPerSample, out totalSamples))
                    return "FLAC STREAMINFO contains invalid stream parameters";

                long metadataStart = input.Position;
                long audioEnd = GetAudioEnd(input);

                // First pass: validate the complete metadata sequence before writing output.
                bool last = (firstHeader[0] & 0x80) != 0;
                int metadataBlocks = 1;
                byte[] header = new byte[4];
                while (!last)
                {
                    if (input.Position > audioEnd - 4 || !ReadExact(input, header, 4))
                        return "FLAC metadata block header is incomplete";
                    int type = header[0] & 0x7F;
                    int length = Read24(header, 1);
                    last = (header[0] & 0x80) != 0;
                    metadataBlocks++;
                    if (metadataBlocks > 65536) return "FLAC contains too many metadata blocks";
                    if (type == 127) return "FLAC contains forbidden metadata block type 127";
                    if (type == 0) return "FLAC contains more than one STREAMINFO block";
                    if (length > audioEnd - input.Position) return "FLAC metadata block exceeds the file length";
                    input.Position += length;
                }

                long audioStart = input.Position;
                if (audioStart >= audioEnd) return "FLAC contains metadata but no audio frames";
                input.Position = audioStart;
                if (!ValidateFirstFrame(input, sampleRate, channels, bitsPerSample, minBlock, maxBlock))
                    return "FLAC first audio frame header is invalid or incompatible with STREAMINFO";
                long audioBytes = audioEnd - audioStart;

                // Second pass: strip known optional blocks, filter seekpoints, and
                // preserve unknown metadata without allocating their payloads.
                input.Position = metadataStart;
                output.Write(magic, 0, 4);
                long streamInfoHeader = output.Position;
                output.WriteByte(0); Write24(output, 34); output.Write(streamInfo, 0, 34);
                long lastKeptHeader = streamInfoHeader;
                last = (firstHeader[0] & 0x80) != 0;

                while (!last)
                {
                    if (!ReadExact(input, header, 4)) return "FLAC metadata block header is incomplete";
                    int type = header[0] & 0x7F;
                    int length = Read24(header, 1);
                    last = (header[0] & 0x80) != 0;

                    // PADDING, APPLICATION, VORBIS_COMMENT, CUESHEET and PICTURE
                    // do not affect decoding. Discard them, including malformed comments.
                    if (type == 1 || type == 2 || type == 4 || type == 5 || type == 6)
                    {
                        input.Position += length;
                        continue;
                    }

                    if (type == 3) // SEEKTABLE: retain valid, ordered entries only.
                    {
                        if ((length % 18) != 0) { input.Position += length; continue; }
                        long blockHeader = output.Position;
                        output.WriteByte((byte)type); Write24(output, 0);
                        int kept = 0;
                        ulong previousSample = 0;
                        ulong previousOffset = 0;
                        long entries = length / 18;
                        byte[] entry = new byte[18];
                        for (long i = 0; i < entries; i++)
                        {
                            if (!ReadExact(input, entry, 18)) return "FLAC SEEKTABLE is incomplete";
                            ulong sample = 0, offset = 0;
                            for (int j = 0; j < 8; j++) sample = (sample << 8) | entry[j];
                            for (int j = 8; j < 16; j++) offset = (offset << 8) | entry[j];
                            int frameSamples = (entry[16] << 8) | entry[17];
                            bool valid = sample != PlaceholderSample && frameSamples > 0 &&
                                (totalSamples == 0 || sample < totalSamples) && offset < (ulong)audioBytes &&
                                (kept == 0 || (sample > previousSample && offset > previousOffset));
                            if (valid)
                            {
                                output.Write(entry, 0, 18); kept++;
                                previousSample = sample; previousOffset = offset;
                            }
                        }
                        if (kept == 0)
                        {
                            output.SetLength(blockHeader);
                            output.Position = blockHeader;
                        }
                        else
                        {
                            long after = output.Position;
                            output.Position = blockHeader + 1;
                            Write24(output, kept * 18);
                            output.Position = after;
                            lastKeptHeader = blockHeader;
                        }
                        continue;
                    }

                    // Types 7-126 are reserved for future metadata. Preserve them
                    // byte-for-byte; type 127 was rejected during the validation pass.
                    long unknownHeader = output.Position;
                    output.WriteByte((byte)type); Write24(output, length);
                    CopyBytes(input, output, length);
                    lastKeptHeader = unknownHeader;
                }

                if (input.Position != audioStart) return "FLAC metadata layout changed during sanitization";

                long resume = output.Position;
                output.Position = lastKeptHeader;
                int firstByte = output.ReadByte();
                output.Position = lastKeptHeader;
                output.WriteByte((byte)(firstByte | 0x80));
                output.Position = resume;

                input.Position = audioStart;
                CopyBytes(input, output, audioBytes);
            }
            return null;
        }
        catch (Exception ex) { return "FLAC preparation failed: " + ex.Message; }
    }
}

// ---- Ogg FLAC container remuxing ----
// Ogg FLAC carries ordinary FLAC metadata and frames in Ogg packets. Rebuild
// the native FLAC stream so the existing Media Foundation playback path can open it.
public static class OggFlacRemuxer
{
    private static bool IsLegacyMapping(byte[] packet)
    {
        return packet != null &&
            packet.Length == 4 &&
            Encoding.ASCII.GetString(packet, 0, 4) == "fLaC";
    }

    private static bool IsOfficialMapping(byte[] packet)
    {
        return packet != null &&
            packet.Length >= 51 &&
            packet[0] == 0x7F &&
            Encoding.ASCII.GetString(packet, 1, 4) == "FLAC" &&
            packet[5] == 1 &&
            packet[6] == 0 &&
            Encoding.ASCII.GetString(packet, 9, 4) == "fLaC";
    }

    private static bool IsStreamInfo(byte[] packet)
    {
        if (packet == null || packet.Length < 4)
            return false;

        int type = packet[0] & 0x7F;
        int length = (packet[1] << 16) |
                     (packet[2] << 8) |
                      packet[3];

        return type == 0 &&
               length == 34 &&
               packet.Length == 38;
    }

    public static bool IsOggFlac(string inputPath)
    {
        try
        {
            using (FileStream input = new FileStream(
                inputPath, FileMode.Open, FileAccess.Read, FileShare.Read))
            {
				if (!SeekToOggStart(input)) return false;
                OggPacketReader ogg = new OggPacketReader(input);
                byte[] first = ogg.NextPacket();

                return IsOfficialMapping(first) ||
                       IsLegacyMapping(first);
            }
        }
        catch
        {
            return false;
        }
    }
	
	private static bool SeekToOggStart(FileStream input)
	{
		byte[] id3 = new byte[10];
		long start = 0;
		if (input.Read(id3, 0, 10) == 10 && id3[0] == 'I' && id3[1] == 'D' && id3[2] == '3' &&
			((id3[6] | id3[7] | id3[8] | id3[9]) & 0x80) == 0)
		{
			long size = ((long)id3[6] << 21) | ((long)id3[7] << 14) | ((long)id3[8] << 7) | id3[9];
			start = 10 + size + (((id3[5] & 0x10) != 0) ? 10 : 0);
		}
		input.Position = start;
		byte[] sig = new byte[4];
		bool ok = input.Read(sig, 0, 4) == 4 && sig[0] == 'O' && sig[1] == 'g' && sig[2] == 'g' && sig[3] == 'S';
		input.Position = start;
		return ok;
	}

    public static string Remux(string inputPath, string outputPath)
    {
        try
        {
            using (FileStream input = new FileStream(
                inputPath, FileMode.Open, FileAccess.Read, FileShare.Read))
            {	
				if (!SeekToOggStart(input)) return "Ogg file does not contain a supported Ogg FLAC stream";
                OggPacketReader ogg = new OggPacketReader(input);

                using (FileStream output = new FileStream(
                    outputPath, FileMode.Create,
                    FileAccess.ReadWrite, FileShare.None))
                {
                    byte[] first = ogg.NextPacket();

                    bool official = IsOfficialMapping(first);
                    bool legacy = IsLegacyMapping(first);

                    if (!official && !legacy)
                        return "Ogg file does not contain a supported Ogg FLAC stream";

                    int headerPackets = 0;
                    bool lastMetadataBlock = false;
                    int metadataPackets = 0;

                    if (official)
                    {
                        headerPackets = (first[7] << 8) | first[8];

                        // First packet contains the native FLAC signature
                        // and the STREAMINFO metadata block.
                        if (!IsStreamInfo(
                            new byte[] {
                                first[13], first[14], first[15], first[16],
                                first[17], first[18], first[19], first[20],
                                first[21], first[22], first[23], first[24],
                                first[25], first[26], first[27], first[28],
                                first[29], first[30], first[31], first[32],
                                first[33], first[34], first[35], first[36],
                                first[37], first[38], first[39], first[40],
                                first[41], first[42], first[43], first[44],
                                first[45], first[46], first[47], first[48],
                                first[49], first[50]
                            }))
                            return "Ogg FLAC is missing a valid STREAMINFO block";

                        byte[] nativeHeader = new byte[first.Length - 9];
                        Buffer.BlockCopy(
                            first, 9, nativeHeader, 0, nativeHeader.Length);

                        output.Write(
                            nativeHeader, 0, nativeHeader.Length);

                        lastMetadataBlock = (first[13] & 0x80) != 0;
                    }
                    else
                    {
                        // Legacy mapping: the first packet contains only
                        // the native FLAC signature.
                        output.Write(first, 0, first.Length);
                    }

                    // Read the remaining metadata packets.
                    while (!lastMetadataBlock &&
                           (!official || headerPackets == 0 ||
                            metadataPackets < headerPackets))
                    {
                        byte[] metadata = ogg.NextPacket();

                        if (metadata == null || metadata.Length < 4)
                            return "Ogg FLAC metadata is incomplete";

                        int blockType = metadata[0] & 0x7F;
                        int blockLength =
                            (metadata[1] << 16) |
                            (metadata[2] << 8) |
                             metadata[3];

                        if (blockType == 127 ||
                            blockLength != metadata.Length - 4)
                            return "Ogg FLAC contains an invalid metadata block";

                        // STREAMINFO must be the first native metadata block.
                        if (metadataPackets == 0 &&
                            legacy && !IsStreamInfo(metadata))
                            return "Ogg FLAC is missing a valid STREAMINFO block";

                        if (metadataPackets == 0 &&
                            official && blockType == 0)
                            return "Ogg FLAC contains duplicate STREAMINFO metadata";

                        output.Write(metadata, 0, metadata.Length);

                        lastMetadataBlock = (metadata[0] & 0x80) != 0;
                        metadataPackets++;
                    }

                    if (!lastMetadataBlock ||
                        (official && headerPackets != 0 &&
                         metadataPackets != headerPackets))
                        return "Ogg FLAC metadata is incomplete";

                    // Copy audio packets unchanged.
                    int audioPackets = 0;
                    byte[] packet;

                    while ((packet = ogg.NextPacket()) != null)
                    {
                        if (packet.Length == 0)
                            continue;

                        output.Write(packet, 0, packet.Length);
                        audioPackets++;
                    }

                    if (audioPackets == 0)
                        return "Ogg FLAC contains no audio frames";

                    // Use the EOS granule position when STREAMINFO
                    // does not contain a total-sample count.
                    long eosGranule = ogg.EosGranule;

                    if (eosGranule > 0 && eosGranule < (1L << 36))
                    {
                        output.Position = 18;

                        byte[] sampleCountBytes = new byte[8];

                        if (output.Read(sampleCountBytes, 0, 8) == 8)
                        {
                            ulong packed = 0;

                            for (int i = 0; i < 8; i++)
                                packed = (packed << 8) | sampleCountBytes[i];

                            ulong oldCount = packed & 0xFFFFFFFFFUL;

                            if (oldCount == 0)
                            {
                                packed = (packed & ~0xFFFFFFFFFUL) |
                                         (ulong)eosGranule;

                                for (int i = 7; i >= 0; i--)
                                {
                                    sampleCountBytes[i] =
                                        (byte)(packed & 0xFF);
                                    packed >>= 8;
                                }

                                output.Position = 18;
                                output.Write(sampleCountBytes, 0, 8);
                            }
                        }
                    }

                    return null;
                }
            }
        }
        catch (Exception ex)
        {
            return "Ogg FLAC remux failed: " + ex.Message;
        }
    }
}

internal class VCodebook
{
    public int Dim, Entries;
    public float[] Vectors;            // Entries * Dim, null when no lookup table
    private List<int> left = new List<int>(), right = new List<int>();

    private static int Ilog(int x) { int r = 0; while (x > 0) { r++; x >>= 1; } return r; }

    private static float Unpack(uint v)
    {
        double mant = v & 0x1FFFFF;
        int exp = (int)((v & 0x7FE00000) >> 21);
        if ((v & 0x80000000) != 0) mant = -mant;
        return (float)(mant * Math.Pow(2.0, exp - 788));
    }

    public static VCodebook Read(VBitReader br)
    {
        if (br.Read(24) != 0x564342) throw new VorbisException("bad codebook sync");
        VCodebook cb = new VCodebook();
        cb.Dim = (int)br.Read(16);
        cb.Entries = (int)br.Read(24);
        int n = cb.Entries;
        int[] len = new int[n];
        bool ordered = br.Read(1) != 0;
        if (!ordered)
        {
            bool sparse = br.Read(1) != 0;
            for (int i = 0; i < n; i++)
            {
                if (sparse) len[i] = br.Read(1) != 0 ? (int)br.Read(5) + 1 : 0;
                else len[i] = (int)br.Read(5) + 1;
            }
        }
        else
        {
            int cur = 0, curLen = (int)br.Read(5) + 1;
            while (cur < n)
            {
                int num = (int)br.Read(Ilog(n - cur));
                if (cur + num > n) throw new VorbisException("bad codebook lengths");
                for (int i = 0; i < num; i++) len[cur + i] = curLen;
                cur += num; curLen++;
                if (num == 0 && curLen > 33) throw new VorbisException("bad codebook lengths");
            }
        }
        cb.BuildTree(len);

        int lookup = (int)br.Read(4);
        if (lookup == 1 || lookup == 2)
        {
            float minv = Unpack(br.Read(32)), delta = Unpack(br.Read(32));
            int valueBits = (int)br.Read(4) + 1;
            bool seq = br.Read(1) != 0;
            int lookupValues;
            if (lookup == 1)
            {
                lookupValues = (int)Math.Floor(Math.Pow(n, 1.0 / cb.Dim));
                while (Pow(lookupValues + 1, cb.Dim) <= n) lookupValues++;
                while (lookupValues > 0 && Pow(lookupValues, cb.Dim) > n) lookupValues--;
            }
            else lookupValues = n * cb.Dim;
            float[] mult = new float[lookupValues];
            for (int i = 0; i < lookupValues; i++) mult[i] = br.Read(valueBits);
            cb.Vectors = new float[n * cb.Dim];
            for (int e = 0; e < n; e++)
            {
                float last = 0; int idiv = 1;
                for (int j = 0; j < cb.Dim; j++)
                {
                    int moff = lookup == 1 ? (e / idiv) % lookupValues : e * cb.Dim + j;
                    float v = mult[moff] * delta + minv + last;
                    if (seq) last = v;
                    cb.Vectors[e * cb.Dim + j] = v;
                    if (lookup == 1) idiv *= lookupValues;
                }
            }
        }
        else if (lookup != 0) throw new VorbisException("bad codebook lookup type");
        if (br.Eop) throw new VorbisException("truncated setup header");
        return cb;
    }

    private static long Pow(int b, int e)
    {
        long r = 1;
        for (int i = 0; i < e; i++) { r *= b; if (r > 100000000L) return r; }
        return r;
    }

    private void BuildTree(int[] len)
    {
        left.Add(0); right.Add(0);
        uint[] avail = new uint[33];
        int k = 0;
        while (k < len.Length && len[k] == 0) k++;
        if (k == len.Length) return;
        Insert(0, len[k], k);
        for (int i = 1; i <= len[k]; i++) avail[i] = 1u << (32 - i);
        for (int i = k + 1; i < len.Length; i++)
        {
            int z = len[i];
            if (z == 0) continue;
            while (z > 0 && avail[z] == 0) z--;
            if (z == 0) throw new VorbisException("over-specified codebook");
            uint res = avail[z]; avail[z] = 0;
            Insert(res, len[i], i);
            if (z != len[i]) for (int y = len[i]; y > z; y--) avail[y] = res + (1u << (32 - y));
        }
    }

    private void Insert(uint code, int length, int entry)
    {
        int node = 0;
        for (int j = 0; j < length; j++)
        {
            int bit = (int)((code >> (31 - j)) & 1);
            List<int> arr = bit == 0 ? left : right;
            if (j == length - 1) { arr[node] = ~entry; return; }
            int next = arr[node];
            if (next == 0) { next = left.Count; left.Add(0); right.Add(0); arr[node] = next; }
            else if (next < 0) throw new VorbisException("bad huffman tree");
            node = next;
        }
    }

    private int[] leftA, rightA;
    public int DecodeScalar(VBitReader br)
    {
        if (leftA == null) { leftA = left.ToArray(); rightA = right.ToArray(); }
        int node = 0;
        while (true)
        {
            int b = (int)br.Read(1);
            if (br.Eop) return -1;
            int next = b == 0 ? leftA[node] : rightA[node];
            if (next == 0) return -1;
            if (next < 0) return ~next;
            node = next;
        }
    }
}

internal class VFloor1
{
    public int[] PartitionClass; public int[] ClassDim, ClassSub, MasterBook;
    public int[][] SubBooks;
    public int Multiplier, RangeBits;
    public int[] X; public int[] Order; public int[] LowN, HighN;
    public int Count;

    private static int Ilog(int x) { int r = 0; while (x > 0) { r++; x >>= 1; } return r; }

    public static VFloor1 Read(VBitReader br)
    {
        VFloor1 f = new VFloor1();
        int parts = (int)br.Read(5);
        f.PartitionClass = new int[parts];
        int maxClass = -1;
        for (int i = 0; i < parts; i++) { f.PartitionClass[i] = (int)br.Read(4); if (f.PartitionClass[i] > maxClass) maxClass = f.PartitionClass[i]; }
        f.ClassDim = new int[maxClass + 1]; f.ClassSub = new int[maxClass + 1]; f.MasterBook = new int[maxClass + 1];
        f.SubBooks = new int[maxClass + 1][];
        for (int i = 0; i <= maxClass; i++)
        {
            f.ClassDim[i] = (int)br.Read(3) + 1;
            f.ClassSub[i] = (int)br.Read(2);
            if (f.ClassSub[i] != 0) f.MasterBook[i] = (int)br.Read(8);
            f.SubBooks[i] = new int[1 << f.ClassSub[i]];
            for (int j = 0; j < f.SubBooks[i].Length; j++) f.SubBooks[i][j] = (int)br.Read(8) - 1;
        }
        f.Multiplier = (int)br.Read(2) + 1;
        f.RangeBits = (int)br.Read(4);
        List<int> xs = new List<int>(); xs.Add(0); xs.Add(1 << f.RangeBits);
        for (int i = 0; i < parts; i++)
            for (int j = 0; j < f.ClassDim[f.PartitionClass[i]]; j++) xs.Add((int)br.Read(f.RangeBits));
        f.X = xs.ToArray(); f.Count = f.X.Length;
        if (f.Count > 65) throw new VorbisException("bad floor");
        // sort order
        f.Order = new int[f.Count];
        for (int i = 0; i < f.Count; i++) f.Order[i] = i;
        int[] xx = f.X;
        Array.Sort(f.Order, delegate(int a, int b) { int c = xx[a].CompareTo(xx[b]); return c != 0 ? c : a.CompareTo(b); });
        // neighbours
        f.LowN = new int[f.Count]; f.HighN = new int[f.Count];
        for (int i = 2; i < f.Count; i++)
        {
            int lo = 0, hi = 1; int loV = -1, hiV = int.MaxValue;
            for (int j = 0; j < i; j++)
            {
                if (f.X[j] < f.X[i] && f.X[j] > loV) { loV = f.X[j]; lo = j; }
                if (f.X[j] > f.X[i] && f.X[j] < hiV) { hiV = f.X[j]; hi = j; }
            }
            f.LowN[i] = lo; f.HighN[i] = hi;
        }
        if (br.Eop) throw new VorbisException("truncated setup header");
        return f;
    }

    private static float[] invDb;
    private static float InvDb(int i)
    {
        if (invDb == null)
        {
            float[] t = new float[256];
            for (int k = 0; k < 256; k++) t[k] = (float)Math.Pow(10.0, (k - 255) * 7.0 / 256.0);
            invDb = t;
        }
        if (i < 0) i = 0; if (i > 255) i = 255;
        return invDb[i];
    }

    private static int RenderPoint(int x0, int y0, int x1, int y1, int x)
    {
        int dy = y1 - y0, adx = x1 - x0, ady = Math.Abs(dy);
        int err = ady * (x - x0);
        int off = err / adx;
        return dy < 0 ? y0 - off : y0 + off;
    }

    private static void RenderLine(int x0, int y0, int x1, int y1, float[] outp, int n)
    {
        int dy = y1 - y0, adx = x1 - x0, ady = Math.Abs(dy);
        int bas = dy / adx;
        int sy = dy < 0 ? bas - 1 : bas + 1;
        ady = ady - Math.Abs(bas) * adx;
        int x = x0, y = y0, err = 0;
        if (x < n) outp[x] = InvDb(y);
        for (x = x0 + 1; x < x1 && x < n; x++)
        {
            err += ady;
            if (err >= adx) { err -= adx; y += sy; } else y += bas;
            outp[x] = InvDb(y);
        }
    }

    // Returns false if the channel carries no floor ("unused"), otherwise fills curve[0..n)
    public bool Decode(VBitReader br, VCodebook[] books, float[] curve, int n)
    {
        if (br.Read(1) == 0) return false;
        int[] range = { 256, 128, 86, 64 };
        int rng = range[Multiplier - 1];
        int rb = Ilog(rng - 1);
        int[] y = new int[Count];
        y[0] = (int)br.Read(rb); y[1] = (int)br.Read(rb);
        int offset = 2;
        for (int i = 0; i < PartitionClass.Length; i++)
        {
            int cls = PartitionClass[i], cdim = ClassDim[cls], cbits = ClassSub[cls];
            int csub = (1 << cbits) - 1, cval = 0;
            if (cbits > 0)
            {
                cval = books[MasterBook[cls]].DecodeScalar(br);
                if (cval < 0) return false;
            }
            for (int j = 0; j < cdim; j++)
            {
                int book = SubBooks[cls][cval & csub];
                cval >>= cbits;
                if (book >= 0)
                {
                    int v = books[book].DecodeScalar(br);
                    if (v < 0) return false;
                    y[offset + j] = v;
                }
                else y[offset + j] = 0;
            }
            offset += cdim;
        }
        if (br.Eop) return false;

        int[] fy = new int[Count]; bool[] flag = new bool[Count];
        fy[0] = y[0]; fy[1] = y[1]; flag[0] = flag[1] = true;
        for (int i = 2; i < Count; i++)
        {
            int lo = LowN[i], hi = HighN[i];
            int pred = RenderPoint(X[lo], fy[lo], X[hi], fy[hi], X[i]);
            int val = y[i];
            int highroom = rng - pred, lowroom = pred;
            int room = (highroom < lowroom ? highroom : lowroom) * 2;
            if (val != 0)
            {
                flag[lo] = flag[hi] = flag[i] = true;
                if (val >= room)
                    fy[i] = highroom > lowroom ? val - lowroom + pred : pred - val + highroom - 1;
                else
                    fy[i] = (val & 1) != 0 ? pred - ((val + 1) >> 1) : pred + (val >> 1);
            }
            else { flag[i] = false; fy[i] = pred; }
        }

        int hx = 0, lx = 0, hy = 0;
        int ly = fy[Order[0]] * Multiplier;
        for (int i = 1; i < Count; i++)
        {
            int idx = Order[i];
            if (flag[idx])
            {
                hy = fy[idx] * Multiplier; hx = X[idx];
                if (hx > lx) RenderLine(lx, ly, hx, hy, curve, n);
                lx = hx; ly = hy;
            }
        }
        if (hx < n)
        {
            float v = InvDb(hy);
            for (int i = hx; i < n; i++) curve[i] = v;
        }
        return true;
    }
}

internal class VResidue
{
    public int Type, Begin, End, PartSize, Classes, ClassBook;
    public int[][] Books;

    public static VResidue Read(VBitReader br, int type)
    {
        VResidue r = new VResidue();
        r.Type = type;
        r.Begin = (int)br.Read(24); r.End = (int)br.Read(24);
        r.PartSize = (int)br.Read(24) + 1;
        r.Classes = (int)br.Read(6) + 1;
        r.ClassBook = (int)br.Read(8);
        int[] cascade = new int[r.Classes];
        for (int i = 0; i < r.Classes; i++)
        {
            int low = (int)br.Read(3), high = 0;
            if (br.Read(1) != 0) high = (int)br.Read(5);
            cascade[i] = high * 8 + low;
        }
        r.Books = new int[r.Classes][];
        for (int i = 0; i < r.Classes; i++)
        {
            r.Books[i] = new int[8];
            for (int j = 0; j < 8; j++)
                r.Books[i][j] = (cascade[i] & (1 << j)) != 0 ? (int)br.Read(8) : -1;
        }
        if (br.Eop) throw new VorbisException("truncated setup header");
        return r;
    }

    // vectors: one array per channel handled together (type 2 passes a single interleaved vector)
    public void Decode(VBitReader br, VCodebook[] books, float[][] vecs, bool[] skip, int size)
    {
        int ch = vecs.Length;
        int begin = Math.Min(Begin, size), end = Math.Min(End, size);
        VCodebook cb = books[ClassBook];
        int cw = cb.Dim;
        int toRead = end - begin;
        if (toRead <= 0) return;
        int partsToRead = toRead / PartSize;
        int[][] cls = new int[ch][];
        for (int j = 0; j < ch; j++) cls[j] = new int[partsToRead + cw + 1];
        bool any = false;
        for (int j = 0; j < ch; j++) if (!skip[j]) any = true;
        if (!any) return;

        for (int pass = 0; pass < 8; pass++)
        {
            int pc = 0;
            while (pc < partsToRead)
            {
                if (pass == 0)
                {
                    for (int j = 0; j < ch; j++)
                    {
                        if (skip[j]) continue;
                        int temp = cb.DecodeScalar(br);
                        if (temp < 0) return;
                        for (int i = cw - 1; i >= 0; i--)
                        {
                            cls[j][i + pc] = temp % Classes;
                            temp /= Classes;
                        }
                    }
                }
                for (int i = 0; i < cw && pc < partsToRead; i++)
                {
                    for (int j = 0; j < ch; j++)
                    {
                        if (skip[j]) continue;
                        int book = Books[cls[j][pc]][pass];
                        if (book < 0) continue;
                        VCodebook vb = books[book];
                        if (vb.Vectors == null) return;
                        int offset = begin + pc * PartSize;
                        float[] v = vecs[j];
                        int dim = vb.Dim;
                        if (Type == 0)
                        {
                            int step = PartSize / dim;
                            for (int k = 0; k < step; k++)
                            {
                                int e = vb.DecodeScalar(br);
                                if (e < 0) return;
                                for (int d = 0; d < dim; d++) v[offset + k + d * step] += vb.Vectors[e * dim + d];
                            }
                        }
                        else
                        {
                            for (int k = 0; k < PartSize; k += dim)
                            {
                                int e = vb.DecodeScalar(br);
                                if (e < 0) return;
                                for (int d = 0; d < dim; d++) v[offset + k + d] += vb.Vectors[e * dim + d];
                            }
                        }
                    }
                    pc++;
                }
            }
        }
    }
}

internal class VMapping
{
    public int Submaps; public int[] Mux; public int[] Mag, Ang; public int[] SubFloor, SubResidue;
}

internal class VMode { public bool Long; public int Mapping; }

internal class VImdct
{
    private int m;          // number of coefficients (n/2)
    private float[] preC, preS, postC, postS, twC, twS;
    private int[] rev;
    private float[] re, im;

    public VImdct(int n)
    {
        m = n / 2;
        int h = m / 2;
        preC = new float[h]; preS = new float[h]; postC = new float[h]; postS = new float[h];
        for (int j = 0; j < h; j++)
        {
            preC[j] = (float)Math.Cos(-Math.PI * j / m); preS[j] = (float)Math.Sin(-Math.PI * j / m);
            postC[j] = (float)Math.Cos(-Math.PI * (j + 0.25) / m); postS[j] = (float)Math.Sin(-Math.PI * (j + 0.25) / m);
        }
        twC = new float[h / 2 + 1]; twS = new float[h / 2 + 1];
        for (int j = 0; j < twC.Length; j++)
        {
            twC[j] = (float)Math.Cos(-2 * Math.PI * j / h); twS[j] = (float)Math.Sin(-2 * Math.PI * j / h);
        }
        rev = new int[h];
        int bits = 0; while ((1 << bits) < h) bits++;
        for (int i = 0; i < h; i++)
        {
            int r = 0; for (int b = 0; b < bits; b++) if ((i & (1 << b)) != 0) r |= 1 << (bits - 1 - b);
            rev[i] = r;
        }
        re = new float[h]; im = new float[h];
    }

    private void Fft()
    {
        int h = re.Length;
        for (int i = 0; i < h; i++)
        {
            int j = rev[i];
            if (j > i) { float t = re[i]; re[i] = re[j]; re[j] = t; t = im[i]; im[i] = im[j]; im[j] = t; }
        }
        for (int size = 2; size <= h; size <<= 1)
        {
            int half = size >> 1, step = h / size;
            for (int start = 0; start < h; start += size)
            {
                for (int k = 0; k < half; k++)
                {
                    float wr = twC[k * step], wi = twS[k * step];
                    int a = start + k, b = a + half;
                    float xr = re[b] * wr - im[b] * wi, xi = re[b] * wi + im[b] * wr;
                    re[b] = re[a] - xr; im[b] = im[a] - xi;
                    re[a] += xr; im[a] += xi;
                }
            }
        }
    }

    // spec[0..m) -> outp[0..2m)
    public void Inverse(float[] spec, float[] outp, float[] z)
    {
        int h = m / 2;
        for (int j = 0; j < h; j++)
        {
            float a = spec[2 * j], b = spec[m - 1 - 2 * j];
            re[j] = a * preC[j] - b * preS[j];
            im[j] = a * preS[j] + b * preC[j];
        }
        Fft();
        for (int p = 0; p < h; p++)
        {
            float ur = re[p] * postC[p] - im[p] * postS[p];
            float ui = re[p] * postS[p] + im[p] * postC[p];
            z[2 * p] = ur;
            z[m - 1 - 2 * p] = -ui;
        }
        int n = 2 * m, half = m / 2;
        for (int i = 0; i < n; i++)
        {
            int mm = i + half; float v;
            if (mm < m) v = z[mm];
            else if (mm < 2 * m) v = -z[2 * m - 1 - mm];
            else v = -z[mm - 2 * m];
            outp[i] = v;
        }
    }
}

internal static class VorbisDecoder
{
    private static int Ilog(int x) { int r = 0; while (x > 0) { r++; x >>= 1; } return r; }

    // Vorbis I mapping type 0 channel order -> ascending WAVE speaker-mask order.
    private static bool TryGetWaveOrder(int ch, out int[] outputToInput, out int mask)
    {
        switch (ch)
        {
            case 1: outputToInput = new int[] { 0 }; mask = 0x0004; return true;
            case 2: outputToInput = new int[] { 0, 1 }; mask = 0x0003; return true;
            case 3: outputToInput = new int[] { 0, 2, 1 }; mask = 0x0007; return true;
            case 4: outputToInput = new int[] { 0, 1, 2, 3 }; mask = 0x0033; return true;
            case 5: outputToInput = new int[] { 0, 2, 1, 3, 4 }; mask = 0x0037; return true;
            case 6: outputToInput = new int[] { 0, 2, 1, 5, 3, 4 }; mask = 0x003F; return true;
            case 7: outputToInput = new int[] { 0, 2, 1, 6, 5, 3, 4 }; mask = 0x070F; return true;
            case 8: outputToInput = new int[] { 0, 2, 1, 7, 5, 6, 3, 4 }; mask = 0x063F; return true;
            default: outputToInput = null; mask = 0; return false;
        }
    }

    public static string Decode(string inPath, out byte[] pcm, out int outputChannels, out int outputRate, out int outputMask)
    {
        pcm = null; outputChannels = 0; outputRate = 0; outputMask = 0;
        using (FileStream fin = new FileStream(inPath, FileMode.Open, FileAccess.Read, FileShare.Read, 65536))
        using (MemoryStream fout = new MemoryStream())
        {
            OggPacketReader ogg = new OggPacketReader(new BufferedStream(fin, 65536));
            byte[] p = ogg.NextPacket();
            if (p == null) return "empty or invalid Ogg file";
            if (p.Length >= 8 && Encoding.ASCII.GetString(p, 0, 8) == "OpusHead") return "OPUS";
            if (p.Length < 30 || p[0] != 1 || Encoding.ASCII.GetString(p, 1, 6) != "vorbis")
                return "Ogg file does not contain Vorbis audio";

            int channels = p[11];
            int rate = p[12] | p[13] << 8 | p[14] << 16 | p[15] << 24;
            if (rate < 8000 || rate > 192000) return "unsupported Vorbis sample rate";
            int bs0 = 1 << (p[28] & 15), bs1 = 1 << (p[28] >> 4);
            int[] outputToInput;
            if (channels < 1 || channels > 8 || !TryGetWaveOrder(channels, out outputToInput, out outputMask))
                return "Vorbis mapping type 0 playback supports 1 to 8 channels (found " + channels + ")";
            if (bs0 < 64 || bs1 < bs0 || bs1 > 8192) return "bad Vorbis block sizes";

            p = ogg.NextPacket();                                  // comment header
            if (p == null || p[0] != 3) return "missing Vorbis comment header";
            p = ogg.NextPacket();                                  // setup header
            if (p == null || p[0] != 5) return "missing Vorbis setup header";

            VBitReader br = new VBitReader(p);
            br.Read(8); for (int i = 0; i < 6; i++) br.Read(8);   // packet type + "vorbis"
            int ncb = (int)br.Read(8) + 1;
            VCodebook[] books = new VCodebook[ncb];
            for (int i = 0; i < ncb; i++) books[i] = VCodebook.Read(br);
            int nt = (int)br.Read(6) + 1;
            for (int i = 0; i < nt; i++) br.Read(16);
            int nf = (int)br.Read(6) + 1;
            VFloor1[] floors = new VFloor1[nf];
            for (int i = 0; i < nf; i++)
            {
                int ft = (int)br.Read(16);
                if (ft != 1) return "this file uses Vorbis floor type " + ft + " (not supported)";
                floors[i] = VFloor1.Read(br);
            }
            int nr = (int)br.Read(6) + 1;
            VResidue[] res = new VResidue[nr];
            for (int i = 0; i < nr; i++)
            {
                int rt = (int)br.Read(16);
                if (rt > 2) return "bad residue type";
                res[i] = VResidue.Read(br, rt);
            }
            int nm = (int)br.Read(6) + 1;
            VMapping[] maps = new VMapping[nm];
            for (int i = 0; i < nm; i++)
            {
                if (br.Read(16) != 0) return "bad mapping type";
                VMapping mp = new VMapping();
                mp.Submaps = br.Read(1) != 0 ? (int)br.Read(4) + 1 : 1;
                int steps = br.Read(1) != 0 ? (int)br.Read(8) + 1 : 0;
                mp.Mag = new int[steps]; mp.Ang = new int[steps];
                for (int s = 0; s < steps; s++)
                {
                    mp.Mag[s] = (int)br.Read(Ilog(channels - 1));
                    mp.Ang[s] = (int)br.Read(Ilog(channels - 1));
                }
                br.Read(2);
                mp.Mux = new int[channels];
                if (mp.Submaps > 1) for (int c = 0; c < channels; c++) mp.Mux[c] = (int)br.Read(4);
                mp.SubFloor = new int[mp.Submaps]; mp.SubResidue = new int[mp.Submaps];
                for (int s = 0; s < mp.Submaps; s++)
                {
                    br.Read(8);
                    mp.SubFloor[s] = (int)br.Read(8); mp.SubResidue[s] = (int)br.Read(8);
                    if (mp.SubFloor[s] >= nf || mp.SubResidue[s] >= nr) return "bad mapping";
                }
                maps[i] = mp;
            }
            int nmodes = (int)br.Read(6) + 1;
            VMode[] modes = new VMode[nmodes];
            for (int i = 0; i < nmodes; i++)
            {
                modes[i] = new VMode();
                modes[i].Long = br.Read(1) != 0;
                br.Read(16); br.Read(16);
                modes[i].Mapping = (int)br.Read(8);
                if (modes[i].Mapping >= nm) return "bad mode";
            }
            if (br.Eop) return "truncated Vorbis setup header";

            // --- audio ---
            VImdct imdctS = new VImdct(bs0), imdctL = new VImdct(bs1);
            float[] winS = MakeSlope(bs0 / 2), winL = MakeSlope(bs1 / 2);
            float[][] prev = null; int prevN = 0;
            float[][] cur = new float[channels][];
            for (int c = 0; c < channels; c++) cur[c] = new float[bs1];
            float[] z = new float[bs1 / 2];
            float[][] spec = new float[channels][];
            float[][] floorCurve = new float[channels][];
            for (int c = 0; c < channels; c++) { spec[c] = new float[bs1 / 2]; floorCurve[c] = new float[bs1 / 2]; }
            bool[] hasFloor = new bool[channels], noRes = new bool[channels];

            long dataBytes = 0;
            byte[] ob = new byte[8192 * channels * 2 * 2];

            while ((p = ogg.NextPacket()) != null)
            {
                VBitReader pr = new VBitReader(p);
                if (pr.Read(1) != 0) continue;                    // not an audio packet
                int mi = (int)pr.Read(Ilog(nmodes - 1));
                if (mi >= nmodes || pr.Eop) continue;
                VMode mode = modes[mi];
                int n = mode.Long ? bs1 : bs0;
                bool prevLong = true, nextLong = true;
                if (mode.Long) { prevLong = pr.Read(1) != 0; nextLong = pr.Read(1) != 0; }
                int half = n / 2;
                VMapping mp = maps[mode.Mapping];

                for (int c = 0; c < channels; c++)
                {
                    Array.Clear(spec[c], 0, half);
                    VFloor1 fl = floors[mp.SubFloor[mp.Mux[c]]];
                    hasFloor[c] = fl.Decode(pr, books, floorCurve[c], half);
                    noRes[c] = !hasFloor[c];
                }
                for (int s = 0; s < mp.Mag.Length; s++)
                {
                    if (!noRes[mp.Mag[s]] || !noRes[mp.Ang[s]]) { noRes[mp.Mag[s]] = false; noRes[mp.Ang[s]] = false; }
                }
                for (int sm = 0; sm < mp.Submaps; sm++)
                {
                    List<int> chans = new List<int>();
                    for (int c = 0; c < channels; c++) if (mp.Mux[c] == sm) chans.Add(c);
                    VResidue rs = res[mp.SubResidue[sm]];
                    int cnt = chans.Count;
                    bool[] skip = new bool[cnt];
                    for (int i = 0; i < cnt; i++) skip[i] = noRes[chans[i]];
                    if (rs.Type == 2)
                    {
                        bool all = true; for (int i = 0; i < cnt; i++) if (!skip[i]) all = false;
                        if (all) continue;
                        float[][] one = new float[1][];
                        one[0] = new float[half * cnt];
                        rs.Decode(pr, books, one, new bool[1], half * cnt);
                        for (int i = 0; i < cnt; i++)
                            for (int k = 0; k < half; k++) spec[chans[i]][k] = one[0][k * cnt + i];
                    }
                    else
                    {
                        float[][] vv = new float[cnt][];
                        for (int i = 0; i < cnt; i++) vv[i] = spec[chans[i]];
                        rs.Decode(pr, books, vv, skip, half);
                    }
                }
                for (int s = mp.Mag.Length - 1; s >= 0; s--)
                {
                    float[] M = spec[mp.Mag[s]], A = spec[mp.Ang[s]];
                    for (int k = 0; k < half; k++)
                    {
                        float m = M[k], a = A[k], nm2, na;
                        if (m > 0) { if (a > 0) { nm2 = m; na = m - a; } else { na = m; nm2 = m + a; } }
                        else { if (a > 0) { nm2 = m; na = m + a; } else { na = m; nm2 = m - a; } }
                        M[k] = nm2; A[k] = na;
                    }
                }

                VImdct im = mode.Long ? imdctL : imdctS;
                // window boundaries
                int lStart, lEnd, rStart, rEnd;
                if (mode.Long && !prevLong) { lStart = n / 4 - bs0 / 4; lEnd = n / 4 + bs0 / 4; }
                else { lStart = 0; lEnd = n / 2; }
                if (mode.Long && !nextLong) { rStart = n * 3 / 4 - bs0 / 4; rEnd = n * 3 / 4 + bs0 / 4; }
                else { rStart = n / 2; rEnd = n; }
                float[] lw = (!mode.Long || !prevLong) ? winS : winL;
                float[] rw = (!mode.Long || !nextLong) ? winS : winL;

                for (int c = 0; c < channels; c++)
                {
                    if (noRes[c] && !hasFloor[c])
                    {
                        Array.Clear(cur[c], 0, n);
                        continue;
                    }
                    float[] sp = spec[c];
                    if (hasFloor[c]) for (int k = 0; k < half; k++) sp[k] *= floorCurve[c][k];
                    else Array.Clear(sp, 0, half);
                    im.Inverse(sp, cur[c], z);
                    float[] o = cur[c];
                    for (int i = 0; i < lStart; i++) o[i] = 0;
                    for (int i = lStart; i < lEnd; i++) o[i] *= lw[i - lStart];
                    for (int i = rStart; i < rEnd; i++) o[i] *= rw[rEnd - 1 - i];
                    for (int i = rEnd; i < n; i++) o[i] = 0;
                }

                if (prev != null)
                {
                    int L = prevN / 4 + n / 4;
                    int needed = L * channels * 2;
                    if (needed > ob.Length) ob = new byte[needed];
                    int w = 0;
                    for (int t = 0; t < L; t++)
                    {
                        for (int outCh = 0; outCh < channels; outCh++)
                        {
                            int c = outputToInput[outCh];
                            float v = 0;
                            int pi = prevN / 2 + t; if (pi < prevN) v += prev[c][pi];
                            int ci = n / 2 - L + t; if (ci >= 0) v += cur[c][ci];
                            int s16 = (int)Math.Round(v * 32768.0f);
                            if (s16 > 32767) s16 = 32767; else if (s16 < -32768) s16 = -32768;
                            ob[w++] = (byte)(s16 & 0xFF); ob[w++] = (byte)((s16 >> 8) & 0xFF);
                        }
                    }
                    fout.Write(ob, 0, w);
                    dataBytes += w;
                }
                // current becomes previous
                if (prev == null) { prev = new float[channels][]; for (int c = 0; c < channels; c++) prev[c] = new float[bs1]; }
                for (int c = 0; c < channels; c++) Array.Copy(cur[c], prev[c], n);
                prevN = n;
            }
            // trim padding from the final block using the granule position of the last page
            long frameBytes = channels * 2;
            if (ogg.EosGranule >= 0 && ogg.EosGranule * frameBytes < dataBytes) dataBytes = ogg.EosGranule * frameBytes;
            if (dataBytes == 0) return "no audio data decoded";
            if (dataBytes > Int32.MaxValue) return "decoded audio is too large for in-memory playback";
            fout.SetLength(dataBytes);
            pcm = fout.ToArray(); outputChannels = channels; outputRate = rate;
            return null;
        }
    }

    // rising half of the Vorbis power-sine window, length = half window
    private static float[] MakeSlope(int len)
    {
        float[] w = new float[len];
        for (int i = 0; i < len; i++)
        {
            double s = Math.Sin((i + 0.5) / (2.0 * len) * Math.PI);
            w[i] = (float)Math.Sin(Math.PI / 2 * s * s);
        }
        return w;
    }
}

internal class AlacBits
{
    private byte[] d;
    private int end;
    public long Pos;                       // absolute bit position
    public AlacBits(byte[] data, int startByte, int length)
    {
        d = data; Pos = (long)startByte * 8; end = startByte + length;
    }
    public AlacBits Fork(long pos)
    {
        AlacBits b = new AlacBits(d, 0, end);
        b.Pos = pos;
        return b;
    }
    public int EndBytes { get { return end; } }
    public bool Overrun { get { return Pos < 0 || Pos > (long)end * 8; } }
    public uint Read(int n)
    {
        if (n <= 0) return 0;
        if (n > 32) throw new ArgumentOutOfRangeException("n", "Read supports at most 32 bits; use Read64 for wider values.");
        if (Pos < 0) throw new InvalidOperationException("ALAC bit position is negative.");
        int bi = (int)(Pos >> 3);
        int off = (int)(Pos & 7);
        ulong acc;
        if (bi + 5 <= end)
            acc = ((ulong)d[bi] << 32) | ((ulong)d[bi + 1] << 24) | ((ulong)d[bi + 2] << 16) | ((ulong)d[bi + 3] << 8) | d[bi + 4];
        else
        {
            acc = 0;
            for (int i = 0; i < 5; i++) { int idx = bi + i; acc = (acc << 8) | (idx >= 0 && idx < end ? (ulong)d[idx] : 0UL); }
        }
        uint r = (uint)((acc >> (40 - off - n)) & ((1UL << n) - 1UL));
        Pos += n;
        return r;
    }
    // 64-bit read for the 33-bit coded residual width used by 32-bit stereo ALAC.
    public ulong Read64(int n)
    {
        if (n <= 0) return 0;
        if (n > 33) throw new ArgumentOutOfRangeException("n", "ALAC coded residual reads are limited to 33 bits.");
        if (Pos < 0) throw new InvalidOperationException("ALAC bit position is negative.");
        int bi = (int)(Pos >> 3);
        int off = (int)(Pos & 7);
        ulong acc = 0;
        for (int i = 0; i < 5; i++)
        {
            int idx = bi + i;
            acc = (acc << 8) | (idx >= 0 && idx < end ? (ulong)d[idx] : 0UL);
        }
        ulong r = (acc >> (40 - off - n)) & ((1UL << n) - 1UL);
        Pos += n;
        return r;
    }
    // A look-ahead may reach the packet boundary. Return the available high bits
    // and zero-pad the remainder without advancing Pos or treating look-ahead as
    // consumed data. Actual reads/skips still set Overrun through Pos.
    public uint Peek(int n)
    {
        if (n <= 0) return 0;
        if (n > 32) throw new ArgumentOutOfRangeException("n", "Peek supports at most 32 bits.");
        if (Pos < 0 || Pos >= (long)end * 8) return 0;
        long remaining = (long)end * 8 - Pos;
        int available = (int)Math.Min((long)n, remaining);
        uint value = Read(available);
        Pos -= available;
        return available == n ? value : (uint)(value << (n - available));
    }
    public int ReadBit()
    {
        int bi = (int)(Pos >> 3);
        int v = bi < end ? ((d[bi] >> (7 - (int)(Pos & 7))) & 1) : 0;
        Pos++;
        return v;
    }
    public void Skip(long n) { Pos += n; }
    public void Align() { Pos = (Pos + 7) & ~7L; }
}

internal class AlacCfg
{
    public int FrameLength, BitDepth, Pb, Mb, Kb, Channels, MaxRun, SampleRate;
	public bool StrictRice;
}

internal class AlacTrack
{
    public byte[] Cookie;                  // 24-byte ALACSpecificConfig
    public int LayoutTag;                  // optional Apple/Core Audio channel layout tag; 0 = absent
    public int Channels, SampleRate;       // from the container (fallbacks only)
    public bool IsCaf;                     // CAF packets are decoded strictly; no silent concealment
    public bool HasPacketTable;            // CAF pakt metadata is present
    public long ValidFrames, PrimingFrames, RemainderFrames;
    // Simple MP4 edit-list trim (media_time and segment duration converted to PCM frames).
    public bool HasMp4Edit;
    public long Mp4PrimingFrames, Mp4ValidFrames;
    public long Mp4TailTolerance;          // frames per movie-timescale tick: precision of the elst duration
    public List<long> Offsets = new List<long>();
    public List<int> Sizes = new List<int>();
    public List<int> PacketFrameCounts = new List<int>();
	public int[] ChannelRoles;
}

internal class AlacWork
{
    public int[] U, V, Pred, Shift;
    public int[][] Chan;
}

internal class AlacWork64
{
    public long[] U, V, Pred, Shift;
    public long[][] Chan;
}

internal static class AlacDecoder
{
    private const int ID_SCE = 0, ID_CPE = 1, ID_LFE = 3, ID_DSE = 4, ID_FIL = 6, ID_END = 7;

    // ---- byte helpers ----
            private static long BE64(byte[] b, int o) { return ((long)BinaryRead.BE32(b, o) << 32) | (long)BinaryRead.BE32(b, o + 4); }
    
	private static bool Header(byte[] f, int pos, int end, out string type, out int body, out int next)
	{
		type = null;
		body = 0;
		next = 0;

		if (f == null || pos < 0 || end < pos || end > f.Length || (long)end - pos < 8)
			return false;

		long size = BinaryRead.BE32(f, pos);
		type = BinaryRead.Tag(f, pos + 4);

		int hdr = 8;

		if (size == 1)
		{
			if ((long)end - pos < 16)
				return false;

			size = BE64(f, pos + 8);
			hdr = 16;
		}
		else if (size == 0)
		{
			size = (long)end - pos;
		}

		if (size < hdr || size > (long)end - pos)
			return false;

		body = pos + hdr;
		next = checked((int)(pos + size));

		return true;
	}

    private static List<int[]> Children(byte[] f, int s, int e, string type)
    {
        List<int[]> list = new List<int[]>();
        int pos = s;
        while (pos + 8 <= e)
        {
            string t; int body, next;
            if (!Header(f, pos, e, out t, out body, out next)) break;
            if (t == type) list.Add(new int[] { body, next });
            if (next <= pos) break;
            pos = next;
        }
        return list;
    }

    // QuickTime can write a zlib-compressed movie header: moov { cmov { dcom 'zlib', cmvd { uint32 size, zlib stream } } }.
    // Returns the decompressed 'moov' atom, the input unchanged when it is not compressed, or null when corrupt/unsupported.
    private static byte[] ExpandCompressedMoov(byte[] moov)
    {
        int hdr = BinaryRead.BE32(moov, 0) == 1 ? 16 : 8;
        int cS, cE, dS, dE, vS, vE;
        if (!First(moov, hdr, moov.Length, "cmov", out cS, out cE)) return moov;
        if (!First(moov, cS, cE, "dcom", out dS, out dE) || dE - dS < 4 || BinaryRead.Tag(moov, dS) != "zlib") return null;
        if (!First(moov, cS, cE, "cmvd", out vS, out vE) || vE - vS < 6) return null;
        uint usz = BinaryRead.BE32(moov, vS);
        if (usz < 16 || usz > 512u * 1024 * 1024) return null;
        byte[] outp = new byte[usz];
        try
        {
            // zlib stream = 2-byte header + raw deflate data + Adler-32; skip the header, the trailer is ignored.
            int zs = vS + 4 + 2;
            using (MemoryStream ms = new MemoryStream(moov, zs, vE - zs))
            using (System.IO.Compression.DeflateStream z = new System.IO.Compression.DeflateStream(ms, System.IO.Compression.CompressionMode.Decompress))
            {
                int got = 0;
                while (got < outp.Length)
                {
                    int r = z.Read(outp, got, outp.Length - got);
                    if (r <= 0) break;
                    got += r;
                }
                if (got != outp.Length) return null;
            }
        }
        catch (InvalidDataException) { return null; }
        if (BinaryRead.Tag(outp, 4) != "moov" || BinaryRead.BE32(outp, 0) == 1) return null;
        return outp;
    }

    private static bool First(byte[] f, int s, int e, string type, out int bs, out int be)
    {
        List<int[]> l = Children(f, s, e, type);
        if (l.Count == 0) { bs = 0; be = 0; return false; }
        bs = l[0][0]; be = l[0][1];
        return true;
    }

    // Finds the 24-byte ALAC config inside a run of atoms: ... 'alac'(size>=36) { version/flags, config } ...
    // It may sit directly in the sample entry, inside a QuickTime 'wave' atom, or in a CAF 'kuki' chunk.
    private static int FindCookie(byte[] f, int s, int e, int depth)
    {
        int pos = s;
        while (pos + 8 <= e)
        {
            string t; int body, next;
            if (!Header(f, pos, e, out t, out body, out next)) break;
            if (t == "alac" && next - body >= 28) return body + 4;
            if (depth < 4 && (t == "wave" || t == "kuki")) { int r = FindCookie(f, body, next, depth + 1); if (r >= 0) return r; }
            if (next <= pos) break;
            pos = next;
        }
        return -1;
    }
	
	private static string ExtractCafCookie(
		byte[] kuki, out byte[] cookie, out int layoutTag)
	{
		cookie = null;
		layoutTag = 0;

		if (kuki == null || kuki.Length == 0)
			return "ALAC: CAF has no usable magic cookie";

		// Raw 24-byte ALACSpecificConfig.
		if (kuki.Length == 24)
		{
			cookie = new byte[24];
			Array.Copy(kuki, 0, cookie, 0, 24);
			return null;
		}

		// Raw configuration followed by a 24-byte channel-layout atom.
		if (kuki.Length == 48 &&
			BinaryRead.BE32(kuki, 24) == 24 &&
			BinaryRead.Tag(kuki, 28) == "chan" &&
			BinaryRead.BE32(kuki, 32) == 0)
		{
			cookie = new byte[24];
			Array.Copy(kuki, 0, cookie, 0, 24);
			layoutTag = unchecked((int)BinaryRead.BE32(kuki, 36));
			return null;
		}

		// Otherwise, parse the payload as a sequence of atoms.
		int pos = 0;
		bool foundAlac = false;

		while (pos < kuki.Length)
		{
			if (kuki.Length - pos < 8)
				return "ALAC: truncated CAF magic-cookie atom header";

			ulong atomSize = BinaryRead.BE32(kuki, pos);
			int headerSize = 8;

			if (atomSize == 1)
			{
				if (kuki.Length - pos < 16)
					return "ALAC: truncated CAF extended atom header";

				long extendedSize = BE64(kuki, pos + 8);
				if (extendedSize < 16)
					return "ALAC: invalid CAF extended atom size";

				atomSize = (ulong)extendedSize;
				headerSize = 16;
			}
			else if (atomSize == 0)
			{
				atomSize = (ulong)(kuki.Length - pos);
			}

			if (atomSize < (ulong)headerSize ||
				atomSize > (ulong)(kuki.Length - pos))
				return "ALAC: invalid CAF magic-cookie atom size";

			int body = pos + headerSize;
			int atomEnd = pos + (int)atomSize;
			string type = BinaryRead.Tag(kuki, pos + 4);

			if (type == "alac")
			{
				// ALAC atom payload: 4-byte version/flags + 24-byte config.
				if (atomEnd - body != 28)
					return "ALAC: invalid CAF ALAC atom size";

				if (foundAlac)
					return "ALAC: duplicate CAF ALAC configuration atom";

				if (BinaryRead.BE32(kuki, body) != 0)
					return "ALAC: unsupported CAF ALAC atom version or flags";

				cookie = new byte[24];
				Array.Copy(kuki, body + 4, cookie, 0, 24);
				foundAlac = true;
			}

			pos = atomEnd;
		}

		if (!foundAlac)
			return "ALAC: CAF has no usable magic cookie";

		return null;
	}

    // Reads the optional 24-byte ALAC channel-layout record immediately after
    // ALACSpecificConfig. Unknown or malformed optional metadata is ignored so
    // files that previously used the baseline channel ordering remain unchanged.
    private static int CookieLayoutTag(byte[] f, int cookiePos, int availableEnd)
    {
        int p = cookiePos + 24;
        if (p < cookiePos || p + 24 > availableEnd) return 0;
        if (BinaryRead.BE32(f, p) != 24 || BinaryRead.Tag(f, p + 4) != "chan" || BinaryRead.BE32(f, p + 8) != 0) return 0;
        return unchecked((int)BinaryRead.BE32(f, p + 12));
    }

    // MP4 'chan' sample-entry atom and CAF 'chan' chunk share the
    // AudioChannelLayout payload: version/flags, layout tag, bitmap, count.
    private static int ContainerLayoutTag(byte[] f, int body, int end)
    {
        if (body < 0 || end - body < 12 || body + 12 > end) return 0;
        if (BinaryRead.BE32(f, body) != 0) return 0; // MP4 chan atom: version 0, flags 0
        return unchecked((int)BinaryRead.BE32(f, body + 4));
    }

    // CAF chan chunks use CAFChannelLayout directly: layoutTag, bitmap,
    // description count. Unlike the MP4 atom, there is no version/flags word.
    private static int CafLayoutTag(byte[] f)
    {
        if (f == null || f.Length < 12) return 0;
        return unchecked((int)BinaryRead.BE32(f, 0));
    }

    private static byte[] ReadAt(FileStream fs, long pos, long len)
    {
        if (pos < 0 || len < 0 || len > int.MaxValue || pos > fs.Length - len)
            throw new EndOfStreamException("truncated or invalid container range");
        byte[] b = new byte[(int)len];
        fs.Position = pos;
        int got = 0;
        while (got < b.Length) { int c = fs.Read(b, got, b.Length - got); if (c <= 0) break; got += c; }
        if (got != b.Length) throw new EndOfStreamException("truncated container data");
        return b;
    }

    // Reads the media/movie timescale and a conservative, common MP4 edit list:
    // one media edit, optionally preceded by one empty edit. Unsupported edit
    // lists are ignored so existing packet playback remains unchanged.
    private static uint Mp4Timescale(byte[] f, int boxStart, int boxEnd, string type)
    {
        int s, e;
        if (!First(f, boxStart, boxEnd, type, out s, out e) || e - s < 16) return 0;
        byte version = f[s];
        int offset = version == 0 ? 12 : (version == 1 ? 20 : -1);
        if (offset < 0 || e - s < offset + 4) return 0;
        return BinaryRead.BE32(f, s + offset);
    }

    private static bool ReadSimpleMp4Edit(byte[] f, int trakStart, int trakEnd,
        uint movieTimescale, uint trackTimescale, int sampleRate,
        out long primingFrames, out long validFrames)
    {
        primingFrames = 0;
        validFrames = 0;
        if (movieTimescale == 0 || trackTimescale == 0 || sampleRate <= 0) return false;

        int edtsS, edtsE, elstS, elstE;
        if (!First(f, trakStart, trakEnd, "edts", out edtsS, out edtsE) ||
            !First(f, edtsS, edtsE, "elst", out elstS, out elstE) ||
            elstE - elstS < 8) return false;

        byte version = f[elstS];
        if (version != 0 && version != 1) return false;
        uint count = BinaryRead.BE32(f, elstS + 4);
        if (count < 1 || count > 2) return false;
        int entrySize = version == 0 ? 12 : 20;
        if ((long)elstS + 8L + (long)count * entrySize > elstE) return false;

        ulong mediaDuration = 0;
        long mediaTime = -1;
        bool foundMedia = false;
        for (int i = 0; i < count; i++)
        {
            int p = elstS + 8 + i * entrySize;
            ulong duration = version == 0 ? BinaryRead.BE32(f, p) : (ulong)BE64(f, p);
            long time = version == 0 ? unchecked((int)BinaryRead.BE32(f, p + 4)) : BE64(f, p + 8);
            int ratePos = p + (version == 0 ? 8 : 16);
            int rateInteger = (short)BinaryRead.BE16(f, ratePos);
            int rateFraction = (short)BinaryRead.BE16(f, ratePos + 2);
            if (rateInteger != 1 || rateFraction != 0) return false;

            if (time == -1)
            {
                // Accept one leading empty edit. Its silence is not synthesized;
                // the existing player remains a media-only PCM playback path.
                if (foundMedia || i != 0) return false;
                continue;
            }
            if (time < 0 || foundMedia) return false;
            foundMedia = true;
            mediaTime = time;
            mediaDuration = duration;
        }

        if (!foundMedia || mediaDuration == 0 || mediaTime < 0) return false;
        try
        {
            decimal start = (decimal)mediaTime * sampleRate / trackTimescale;
            decimal valid = (decimal)mediaDuration * sampleRate / movieTimescale;
            primingFrames = (long)decimal.Round(start, 0, MidpointRounding.AwayFromZero);
            validFrames = (long)decimal.Round(valid, 0, MidpointRounding.AwayFromZero);
            return primingFrames >= 0 && validFrames > 0;
        }
        catch { primingFrames = 0; validFrames = 0; return false; }
    }

    // ---- MP4 / M4A / MOV (including fragmented files) ----
    private static string ParseMp4(FileStream fs, out AlacTrack tr)
    {
        tr = null;
        long len = fs.Length, pos = 0;
        byte[] moov = null;
        List<byte[]> moofs = new List<byte[]>();
        List<long> moofPos = new List<long>();
        byte[] h = new byte[16];
		bool oversizedMoof = false;
        while (pos + 8 <= len)
        {
            fs.Position = pos;
            if (fs.Read(h, 0, 8) != 8) break;
            long size = BinaryRead.BE32(h, 0);
            string type = BinaryRead.Tag(h, 4);
            int hdr = 8;
            if (size == 1)
            {
                if (fs.Read(h, 8, 8) != 8) break;
                size = BE64(h, 8); hdr = 16;
            }
            else if (size == 0) size = len - pos;
            if (size < hdr) break;
            if (pos + size > len) size = len - pos;
            if (type == "moov")
            {
                if (size > 512L * 1024 * 1024) return "NOT_ALAC";
                moov = ReadAt(fs, pos, size);
            }
            else if (type == "moof")
            {
                if (size >= 64L * 1024 * 1024) 
				{
					oversizedMoof = true;
				}
				else
				{
					moofs.Add(ReadAt(fs, pos, size)); moofPos.Add(pos);
				}
				
            }
            pos += size;
        }
        if (moov == null) return "NOT_ALAC";
        moov = ExpandCompressedMoov(moov);
        if (moov == null) return "ALAC: corrupt or unsupported compressed movie header (cmov)";
		if (oversizedMoof) return "ALAC: fragmented MP4 moof exceeds the 64 MiB limit";
        byte[] f = moov;
        uint movieTimescale = Mp4Timescale(f, 8, f.Length, "mvhd");

        int stblS = 0, stblE = 0; 
		uint trackId = 0;
		bool trackIdKnown = false;
        AlacTrack t = null;
        foreach (int[] trak in Children(f, 8, f.Length, "trak"))
        {
            int mdS, mdE, mnS, mnE, sbS, sbE, sdS, sdE, tkS, tkE;
            if (!First(f, trak[0], trak[1], "mdia", out mdS, out mdE)) continue;
            if (!First(f, mdS, mdE, "minf", out mnS, out mnE)) continue;
            if (!First(f, mnS, mnE, "stbl", out sbS, out sbE)) continue;
            if (!First(f, sbS, sbE, "stsd", out sdS, out sdE)) continue;
            // stsd: version/flags(4) entry_count(4) then the sample entries
            string et; int eb, en;
            if (!Header(f, sdS + 8, sdE, out et, out eb, out en)) continue;
            if (et != "alac") continue;
            // AudioSampleEntry: 6 reserved + dref(2) + version(2) revision(2) vendor(4) channels(2) size(2) id(2) pkt(2) rate(4)
            if (eb + 28 > en) continue;
            int ver = BinaryRead.BE16(f, eb + 8);
            int childStart = eb + 28 + (ver == 1 ? 16 : (ver == 2 ? 36 : 0));
            int ck = FindCookie(f, childStart, en, 0);
            if (ck < 0 || ck + 24 > f.Length) continue;
            t = new AlacTrack();
            t.Cookie = new byte[24];
            Array.Copy(f, ck, t.Cookie, 0, 24);
            t.LayoutTag = CookieLayoutTag(f, ck, en);
            if (t.LayoutTag == 0)
            {
                int chanS, chanE;
                if (First(f, childStart, en, "chan", out chanS, out chanE))
                    t.LayoutTag = ContainerLayoutTag(f, chanS, chanE);
            }
            if (ver < 2) { t.Channels = BinaryRead.BE16(f, eb + 16); t.SampleRate = (int)(BinaryRead.BE32(f, eb + 24) >> 16); }   // v2 layout differs; the cookie is authoritative
            if (First(f, trak[0], trak[1], "tkhd", out tkS, out tkE))
			{
				if (tkE - tkS < 16)
					return "ALAC: truncated tkhd";
				byte tkhdVersion = f[tkS];
				int trackIdOffset;
				if (tkhdVersion == 0)
					trackIdOffset = 12;
				else if (tkhdVersion == 1)
					trackIdOffset = 20;
				else
					return "ALAC: unsupported tkhd version";
				if (tkE - tkS < trackIdOffset + 4)
					return "ALAC: truncated tkhd track ID";
				trackId = BinaryRead.BE32(f, tkS + trackIdOffset);
				if (trackId == 0)
					return "ALAC: invalid target track ID";
				trackIdKnown = true;
			}
            // Apply only the common single-media-edit form. If metadata is
            // absent or complex, leave the existing decode path untouched.
            uint trackTimescale = Mp4Timescale(f, mdS, mdE, "mdhd");
            int alacRate = (int)BinaryRead.BE32(t.Cookie, 20);
            if (alacRate <= 0) alacRate = t.SampleRate;
            long editPriming, editValid;
            if (ReadSimpleMp4Edit(f, trak[0], trak[1], movieTimescale,
                trackTimescale, alacRate, out editPriming, out editValid))
            {
                t.HasMp4Edit = true;
                t.Mp4PrimingFrames = editPriming;
                t.Mp4ValidFrames = editValid;
                t.Mp4TailTolerance = ((long)alacRate + (long)movieTimescale - 1) / (long)movieTimescale;
            }
            stblS = sbS; stblE = sbE;
            break;
        }
        if (t == null) return "NOT_ALAC";
		if (!trackIdKnown)
			return "ALAC: unable to determine target track ID";

        // Fragmented MP4 may place default sample sizes in mvex/trex rather
        // than tfhd. Keep one default per track because preceding traf boxes
        // (including other tracks) determine the implicit base of later trafs.
        Dictionary<uint, uint> trexDefaultSampleSizes = new Dictionary<uint, uint>();
        foreach (int[] mvex in Children(f, 8, f.Length, "mvex"))
        {
            foreach (int[] trex in Children(f, mvex[0], mvex[1], "trex"))
            {
                int ts = trex[0];
                if (trex[1] - ts < 24) continue; // full-box header + five uint32 fields
                uint id = BinaryRead.BE32(f, ts + 4);
				if (id == 0)
					return "ALAC: invalid trex track ID";
                uint sampleSize = BinaryRead.BE32(f, ts + 16);
                trexDefaultSampleSizes[id] = sampleSize;
            }
        }

        // ---- classic sample tables ----
        int a, b;
        if (First(f, stblS, stblE, "stsz", out a, out b) && b - a >= 12)
        {
            uint fixedSize = BinaryRead.BE32(f, a + 4);
            int count = (int)BinaryRead.BE32(f, a + 8);
            int scS, scE, coS, coE;
            bool co64 = false;
            bool haveSc = First(f, stblS, stblE, "stsc", out scS, out scE);
            bool haveCo = First(f, stblS, stblE, "stco", out coS, out coE);
            if (!haveCo) { haveCo = First(f, stblS, stblE, "co64", out coS, out coE); co64 = haveCo; }
            if (count > 0 && haveSc && haveCo)
            {
                if (fixedSize == 0 && (long)a + 12 + 4L * count > b) return "ALAC: truncated stsz";
                int scCount = (int)BinaryRead.BE32(f, scS + 4);
                int chunks = (int)BinaryRead.BE32(f, coS + 4);
                if (scCount < 1 || (long)scS + 8 + 12L * scCount > scE) return "ALAC: bad stsc";
                if ((long)coS + 8 + (co64 ? 8L : 4L) * chunks > coE) return "ALAC: bad chunk table";
                int sample = 0, scIdx = 0;
                for (int chunk = 0; chunk < chunks && sample < count; chunk++)
                {
                    while (scIdx + 1 < scCount && (long)BinaryRead.BE32(f, scS + 8 + (scIdx + 1) * 12) <= chunk + 1) scIdx++;
                    int perChunk = (int)BinaryRead.BE32(f, scS + 8 + scIdx * 12 + 4);
                    long offset = co64 ? BE64(f, coS + 8 + chunk * 8) : (long)BinaryRead.BE32(f, coS + 8 + chunk * 4);
                    for (int s = 0; s < perChunk && sample < count; s++, sample++)
                    {
                        long size = fixedSize != 0 ? fixedSize : (long)BinaryRead.BE32(f, a + 12 + sample * 4);
                        if (size <= 0 || size > 16777216) return "ALAC: bad packet size";
                        t.Offsets.Add(offset); t.Sizes.Add((int)size);
                        offset += size;
                    }
                }
            }
        }

        // ---- fragments ----
        for (int m = 0; m < moofs.Count; m++)
        {
            byte[] mf = moofs[m];
            long moofStart = moofPos[m];
            long previousTrafDataEnd = moofStart;
            bool previousTrafDataEndKnown = true;
            int trafIndex = 0;
            foreach (int[] traf in Children(mf, 8, mf.Length, "traf"))
            {
                int hs, he;
                if (!First(mf, traf[0], traf[1], "tfhd", out hs, out he) || he - hs < 8)
                {
                    trafIndex++;
                    continue;
                }
                int tflags = (int)(BinaryRead.BE32(mf, hs) & 0xFFFFFF);
                uint thisTrackId = BinaryRead.BE32(mf, hs + 4);
				if (thisTrackId == 0)
					return "ALAC: invalid tfhd track ID";
				bool isTargetTrack = thisTrackId == trackId;
                int p = hs + 8;

                long baseOff;
                bool baseOffKnown;
                if ((tflags & 0x1) != 0)
                {
                    if (p + 8 > he) return "ALAC: truncated tfhd base-data-offset";
                    baseOff = BE64(mf, p); p += 8;
                    baseOffKnown = true;
                }
                else if ((tflags & 0x020000) != 0 || trafIndex == 0)
                {
                    // default-base-is-moof, or the first traf's implicit base.
                    baseOff = moofStart;
                    baseOffKnown = true;
                }
                else
                {
                    // Without either tfhd base flag, later trafs inherit the
                    // end of the preceding traf's media data, not moofStart.
                    if (!previousTrafDataEndKnown && isTargetTrack)
                        return "ALAC: cannot resolve implicit fragment data base";
                    baseOff = previousTrafDataEnd;
                    baseOffKnown = previousTrafDataEndKnown;
                }

                if ((tflags & 0x2) != 0) p += 4; // sample_description_index
                if ((tflags & 0x8) != 0) p += 4; // default_sample_duration
                uint defSize = 0;
                uint trexSize;
                if (trexDefaultSampleSizes.TryGetValue(thisTrackId, out trexSize)) defSize = trexSize;
                if ((tflags & 0x10) != 0)
                {
                    if (p + 4 > he) return "ALAC: truncated tfhd default_sample_size";
                    defSize = BinaryRead.BE32(mf, p); p += 4;
                }
                if ((tflags & 0x20) != 0) p += 4; // default_sample_flags
                if (p > he) return "ALAC: truncated tfhd";

                long cur = baseOff;
                long trafDataEnd = baseOff;
                bool trafDataEndKnown = baseOffKnown;
                foreach (int[] trun in Children(mf, traf[0], traf[1], "trun"))
                {
                    bool runPositionKnown = trafDataEndKnown;
                    int q = trun[0];
                    if (trun[1] - q < 8) return "ALAC: truncated trun header";
                    int rflags = (int)(BinaryRead.BE32(mf, q) & 0xFFFFFF);
                    int cnt = (int)BinaryRead.BE32(mf, q + 4); q += 8;
                    if ((rflags & 0x1) != 0)
                    {
                        if (q + 4 > trun[1]) return "ALAC: truncated trun data_offset";
                        cur = baseOff + unchecked((int)BinaryRead.BE32(mf, q)); q += 4;
                        runPositionKnown = baseOffKnown;
                    }
                    if ((rflags & 0x4) != 0) q += 4;
                    if (q > trun[1]) return "ALAC: truncated trun flags";
                    for (int i = 0; i < cnt; i++)
                    {
                        if ((rflags & 0x100) != 0) q += 4;
                        long size = defSize;
                        if ((rflags & 0x200) != 0)
                        {
                            if (q + 4 > trun[1]) return "ALAC: truncated trun sample size";
                            size = BinaryRead.BE32(mf, q); q += 4;
                        }
                        if ((rflags & 0x400) != 0) q += 4;
                        if ((rflags & 0x800) != 0) q += 4;
                        if (q > trun[1]) return "ALAC: truncated trun sample fields";
                        if (size <= 0 || size > 16777216)
                        {
                            if (isTargetTrack) return "ALAC: bad fragment packet size";
                            runPositionKnown = false;
                            continue;
                        }
                        if (isTargetTrack)
                        {
                            if (!runPositionKnown) return "ALAC: cannot resolve implicit fragment data base";
                            t.Offsets.Add(cur); t.Sizes.Add((int)size);
                        }
                        if (runPositionKnown) cur += size;
                    }
                    trafDataEndKnown = runPositionKnown;
                    if (trafDataEndKnown) trafDataEnd = cur;
                }
                previousTrafDataEnd = trafDataEnd;
                previousTrafDataEndKnown = trafDataEndKnown;
                trafIndex++;
            }
        }
        if (t.Offsets.Count == 0) return "ALAC: no packets";
        tr = t;
        return null;
    }

    // ---- Core Audio Format (.caf) ----
    // CAF packet-table integers are unsigned, most-significant-group-first base-128 values.
    // At most ten bytes are needed for UInt64; reject truncation and overflow explicitly.
    private static bool ReadCafVarInt(byte[] data, ref long pos, out ulong value)
    {
        value = 0;
        if (data == null || pos < 0 || pos > data.Length) return false;
        for (int count = 0; count < 10; count++)
        {
            if (pos >= data.Length) return false;
            int b = data[(int)pos++];
            if (value > (UInt64.MaxValue >> 7)) return false;
            value = (value << 7) | (uint)(b & 0x7F);
            if ((b & 0x80) == 0) return true;
        }
        return false; // ten continuation bytes cannot form a valid UInt64 varint
    }

    // ---- Core Audio Format (.caf), ALAC only ----
    private static string ParseCaf(FileStream fs, out AlacTrack tr)
    {
        tr = null;
        long len = fs.Length;
        if (len < 8) return "ALAC: truncated CAF header";
        byte[] fileHeader = ReadAt(fs, 0, 8);
        if (BinaryRead.Tag(fileHeader, 0) != "caff" || BinaryRead.BE16(fileHeader, 4) != 1)
            return "ALAC: unsupported or malformed CAF header";

        AlacTrack t = new AlacTrack();
        t.IsCaf = true;
        bool sawDesc = false, sawData = false, sawPakt = false, sawKuki = false, sawChan = false;
        uint bytesPerPacket = 0, framesPerPacket = 0;
        byte[] kuki = null, pakt = null, chan = null;
        long dataStart = -1, dataSize = 0;
        long pos = 8;

        // CAF requires desc immediately after the file header and exactly one data chunk.
        if (len - pos < 12) return "ALAC: truncated CAF description chunk header";
        byte[] firstHeader = ReadAt(fs, pos, 12);
        if (BinaryRead.Tag(firstHeader, 0) != "desc") return "ALAC: CAF description chunk must be first";

        while (pos < len)
        {
            if (len - pos < 12) return "ALAC: truncated CAF chunk header";
            byte[] h = ReadAt(fs, pos, 12);
            string type = BinaryRead.Tag(h, 0);
            long size = BE64(h, 4);
            long body = pos + 12;

            if (size == -1)
            {
                // Only the final Audio Data chunk may have an unknown size.
                if (type != "data") return "ALAC: invalid unknown-length CAF chunk";
                size = len - body;
            }
            if (size < 0 || size > len - body)
                return "ALAC: CAF chunk exceeds file bounds";

            if (type == "desc")
            {
                if (sawDesc) return "ALAC: duplicate CAF description chunk";
                if (pos != 8 || size != 32) return "ALAC: malformed CAF description";
                byte[] d = ReadAt(fs, body, 32);
                sawDesc = true;
                if (BinaryRead.Tag(d, 8) != "alac") 
					return "NOT_ALAC";
				uint af = BinaryRead.BE32(d, 12);
				if (af > 4)
					return "ALAC: unsupported CAF ALAC format flags";

                double sr = BitConverter.ToDouble(new byte[] { d[7], d[6], d[5], d[4], d[3], d[2], d[1], d[0] }, 0);
                if (Double.IsNaN(sr) || Double.IsInfinity(sr) || sr < 1.0 || sr > 768000.0)
                    return "ALAC: invalid CAF sample rate";
                t.SampleRate = (int)Math.Round(sr);
                bytesPerPacket = BinaryRead.BE32(d, 16);
                framesPerPacket = BinaryRead.BE32(d, 20);
                uint descChannels = BinaryRead.BE32(d, 24);
                if (descChannels == 0 || descChannels > 8 || bytesPerPacket > 16777216 || framesPerPacket > 65536)
                    return "ALAC: invalid CAF packet description";
                t.Channels = (int)descChannels;
                // mBitsPerChannel is intentionally not used for ALAC decoding; the cookie is authoritative.
            }
            else if (type == "kuki")
            {
                if (sawKuki) return "ALAC: duplicate CAF magic-cookie chunk";
                if (size <= 0 || size >= 65536) return "ALAC: invalid CAF magic-cookie size";
                kuki = ReadAt(fs, body, size);
                sawKuki = true;
            }
            else if (type == "chan")
            {
                if (sawChan) return "ALAC: duplicate CAF channel-layout chunk";
                if (size < 12 || size >= 65536) return "ALAC: invalid CAF channel-layout chunk";
                chan = ReadAt(fs, body, size);
                sawChan = true;
            }
            else if (type == "pakt")
            {
                if (sawPakt) return "ALAC: duplicate CAF packet-table chunk";
                if (size < 24 || size >= 256L * 1024 * 1024)
                    return "ALAC: invalid CAF packet-table size";
                pakt = ReadAt(fs, body, size);
                sawPakt = true;
            }
            else if (type == "data")
            {
                if (sawData) return "ALAC: duplicate CAF data chunk";
                if (!sawDesc) return "ALAC: CAF data chunk precedes description";
                if (size < 4) return "ALAC: truncated CAF data chunk edit count";
				// mEditCount (first 4 bytes) is only an edit counter; the packets after it are valid at any value.
                sawData = true;
                dataStart = body + 4; // four-byte edit count precedes encoded packets
                dataSize = size - 4;
            }

            pos = body + size;
            if (type == "data" && BE64(h, 4) == -1 && pos != len)
                return "ALAC: unknown-length CAF data chunk is not final";
        }

        if (!sawDesc || !sawData || dataStart < 0 || dataSize <= 0)
            return "ALAC: incomplete CAF file";
        if (kuki == null) return "ALAC: CAF has no magic cookie";

		string cookieError = ExtractCafCookie(
			kuki, out t.Cookie, out t.LayoutTag);

		if (cookieError != null)
			return cookieError;
		if (chan != null)
		{
			string layoutError;
			t.ChannelRoles = ResolveCafChannelLayout(
				chan, t.Channels, out layoutError);

			if (layoutError != null)
				return "ALAC: " + layoutError;

			if (t.LayoutTag == 0)
				t.LayoutTag = CafLayoutTag(chan);
		}
		int cookieCh = t.Cookie[9];  
		if (cookieCh < 1 || cookieCh > 8)
			return "ALAC: cookie channel count (" + cookieCh + ") is out of range";
		if (cookieCh != t.Channels)
			return "ALAC: cookie channel count (" + cookieCh + ") disagrees with CAF desc (" + t.Channels + ")";

        bool variablePackets = bytesPerPacket == 0 || framesPerPacket == 0;
        if (variablePackets && !sawPakt)
            return "ALAC: CAF variable packet layout requires a packet table";

        long packets = 0, validFrames = -1, priming = 0, remainder = 0;
        long p = 24;
        if (sawPakt)
        {
            packets = BE64(pakt, 0);
            validFrames = BE64(pakt, 8);
            priming = unchecked((int)BinaryRead.BE32(pakt, 16));
            remainder = unchecked((int)BinaryRead.BE32(pakt, 20));
            if (validFrames <= 0 || priming < 0 || remainder < 0 || packets < 0 || packets > 10000000)
                return "ALAC: invalid CAF packet-table frame counts";
            if (validFrames > Int64.MaxValue - priming - remainder)
                return "ALAC: CAF packet-table frame count overflow";
        }

        long off = dataStart;
        long dataEnd = dataStart + dataSize;
        if (!variablePackets)
        {
            // Constant bytes and frames per packet: pakt is optional and, when present, has no entries.
            if (bytesPerPacket == 0 || framesPerPacket == 0 || dataSize % bytesPerPacket != 0)
                return "ALAC: CAF constant packet layout is inconsistent with its description";
            if (sawPakt && (packets != 0 || pakt.Length != 24))
                return "ALAC: invalid CAF constant-rate packet table";
            packets = dataSize / bytesPerPacket;
            if (packets <= 0 || packets > 10000000)
                return "ALAC: invalid CAF constant packet count";
            if (framesPerPacket > 65536) return "ALAC: invalid CAF frames per packet";
            for (long i = 0; i < packets; i++)
            {
                t.Offsets.Add(off);
                t.Sizes.Add((int)bytesPerPacket);
                t.PacketFrameCounts.Add((int)framesPerPacket);
                off += bytesPerPacket;
            }
        }
        else
        {
            if (packets <= 0) return "ALAC: invalid CAF variable packet count";
            for (long i = 0; i < packets; i++)
            {
                ulong first;
                if (!ReadCafVarInt(pakt, ref p, out first))
                    return "ALAC: invalid or truncated CAF packet-table entry";

                ulong packetSize;
                ulong packetFrames;
                if (bytesPerPacket == 0)
                {
                    packetSize = first;
                    packetFrames = framesPerPacket;
                    if (framesPerPacket == 0 && !ReadCafVarInt(pakt, ref p, out packetFrames))
                        return "ALAC: truncated CAF packet frame-count entry";
                }
                else
                {
                    packetSize = bytesPerPacket;
                    packetFrames = first;
                }

                if (packetSize == 0 || packetSize > 16777216 || packetFrames == 0 || packetFrames > 65536)
                    return "ALAC: invalid CAF packet size or frame count";
                if (off > dataEnd || packetSize > (ulong)(dataEnd - off))
                    return "ALAC: CAF packet exceeds data chunk";
                t.Offsets.Add(off);
                t.Sizes.Add((int)packetSize);
                t.PacketFrameCounts.Add((int)packetFrames);
                off += (long)packetSize;
            }
            // Extra pakt bytes may be reserved/padding; the declared packet count controls valid entries.
        }

        if (off != dataEnd) return "ALAC: CAF packet sizes do not exactly cover the data chunk";
        if (sawPakt)
        {
            t.HasPacketTable = true;
            t.ValidFrames = validFrames;
            t.PrimingFrames = priming;
            t.RemainderFrames = remainder;
        }
        tr = t;
        return null;
    }

    // ---- channel layouts (Apple's default ALAC element order -> stereo downmix gains) ----
    // role codes: 0=L 1=R 2=C 3=LFE 4=Ls 5=Rs 6=Cs 7=Lc 8=Rc
    private static readonly int[][] Roles = new int[][] {
        new int[] { 2 },
        new int[] { 0, 1 },
        new int[] { 2, 0, 1 },
        new int[] { 2, 0, 1, 6 },
        new int[] { 2, 0, 1, 4, 5 },
        new int[] { 2, 0, 1, 4, 5, 3 },
        new int[] { 2, 0, 1, 4, 5, 6, 3 },
        new int[] { 2, 7, 8, 0, 1, 4, 5, 3 }
    };

    // Windows speaker-position bits for each role (L R C LFE Ls Rs Cs Lc Rc)
	private static int RoleBit(int role)
	{
		switch (role)
		{
			case 0:  return 0x00001; // FL
			case 1:  return 0x00002; // FR
			case 2:  return 0x00004; // FC
			case 3:  return 0x00008; // LFE
			case 4:  return 0x00010; // BL
			case 5:  return 0x00020; // BR
			case 6:  return 0x00100; // BC
			case 7:  return 0x00040; // FLC
			case 8:  return 0x00080; // FRC
			case 9:  return 0x00200; // SL
			case 10: return 0x00400; // SR
			case 11: return 0x00800; // Top center
			case 12: return 0x01000; // Top-front left
			case 13: return 0x02000; // Top-front center
			case 14: return 0x04000; // Top-front right
			case 15: return 0x08000; // Top-back left
			case 16: return 0x10000; // Top-back center
			case 17: return 0x20000; // Top-back right
			default:
				throw new ArgumentOutOfRangeException(
					"role", role, "Unsupported speaker role.");
		}
	}
	
	private static int CafChannelRole(uint label)
	{
		switch (label)
		{
			case 1:  return 0;  // Left
			case 2:  return 1;  // Right
			case 3:  return 2;  // Center
			case 4:  return 3;  // LFE
			case 5:  return 4;  // Left surround
			case 6:  return 5;  // Right surround
			case 7:  return 7;  // Left center
			case 8:  return 8;  // Right center
			case 9:  return 6;  // Center surround
			case 10: return 9;  // Left surround direct / side left
			case 11: return 10; // Right surround direct / side right
			case 12: return 11; // Top-center surround
			case 13: return 12; // Vertical-height left / top-front left
			case 14: return 13; // Vertical-height center / top-front center
			case 15: return 14; // Vertical-height right / top-front right
			case 16: return 15; // Top-back left
			case 17: return 16; // Top-back center
			case 18: return 17; // Top-back right
			case 33: return 4;  // Rear surround left
			case 34: return 5;  // Rear surround right
			case 44: return 6;  // Center surround direct
			default: return -1;
		}
	}

	private static int[] ResolveCafChannelLayout(
		byte[] f, int channels, out string error)
	{
		error = null;

		if (f == null || f.Length < 12 || channels < 1 || channels > 8)
		{
			error = "invalid CAF channel-layout chunk";
			return null;
		}

		uint tag = BinaryRead.BE32(f, 0);
		uint bitmap = BinaryRead.BE32(f, 4);
		uint count = BinaryRead.BE32(f, 8);

		if (count > (uint)((f.Length - 12) / 20) ||
			f.Length != 12 + (long)count * 20)
		
		{
			error = "truncated CAF channel descriptions";
			return null;
		}

		if (tag != 0 && tag != 0x00010000)
		{
			int tagChannels = (int)(tag & 0xFFFF);
			if (tagChannels != channels)
			{
				error = "CAF channel-layout tag channel count (" + tagChannels + ") disagrees with the ALAC channel count (" + channels + ")";
				return null;				
			}
			int[] predefined = LayoutRoles(channels, unchecked((int)tag));

			if (predefined != null)
				return predefined;
		}

		// Resolve the Core Audio channel bitmap.
		if (bitmap != 0)
		{
			List<int> roles = new List<int>();
			bool[] seen = new bool[18];

			for (int bit = 0; bit < 32; bit++)
			{
				if ((bitmap & (1u << bit)) == 0)
					continue;

				int role;

				switch (bit)
				{
					case 0:  role = 0;  break; // Left
					case 1:  role = 1;  break; // Right
					case 2:  role = 2;  break; // Center
					case 3:  role = 3;  break; // LFE
					case 4:  role = 4;  break; // Left surround
					case 5:  role = 5;  break; // Right surround
					case 6:  role = 7;  break; // Left center
					case 7:  role = 8;  break; // Right center
					case 8:  role = 6;  break; // Center surround
					case 9:  role = 9;  break; // Left surround direct
					case 10: role = 10; break; // Right surround direct
					case 11: role = 11; break; // Top-center surround
					case 12: role = 12; break; // Vertical-height left
					case 13: role = 13; break; // Vertical-height center
					case 14: role = 14; break; // Vertical-height right
					case 15: role = 15; break; // Top-back left
					case 16: role = 16; break; // Top-back center
					case 17: role = 17; break; // Top-back right

					default:
						error = "CAF channel bitmap contains unsupported speaker positions";
						return null;
				}
				if (seen[role])
				{
					error = "CAF channel bitmap contains duplicate speaker positions";
					return null;
				}
				
				seen[role] = true;
				roles.Add(role);

			}

			if (roles.Count != channels)
			{
				error = "CAF channel bitmap does not match the ALAC channel count";
				return null;
			}

			return roles.ToArray();
		}

		// Resolve explicit channel descriptions.
		if (count != 0)
		{
			if (count != (uint)channels)
			{
				error = "CAF channel-description count does not match the ALAC channel count";
				return null;
			}

			int[] roles = new int[channels];
			bool[] seen = new bool[18];

			for (int i = 0; i < channels; i++)
			{
				int p = 12 + (i * 20);
				uint label = BinaryRead.BE32(f, p);

				int role = CafChannelRole(label);

				if (role < 0)
				{
					error = "CAF contains an unsupported channel label: " + label;
					return null;
				}
				
				if (seen[role])
				{
					error = "CAF channel descriptions contain duplicate speaker positions";
					return null;
				}
				
				seen[role] = true;
				roles[i] = role;
			}

			return roles;
		}

		// No usable layout metadata; retain the existing fallback.
		// Unrecognised (but channel-count-consistent) layout tags fall back to the baseline ALAC order.

		return null;
	}

    // Apple's documented ALAC cookie channel-layout tags. The role arrays are
    // in encoded stream order; unknown tags deliberately fall back to baseline.
    private static int[] LayoutRoles(int channels, int tag)
    {
        switch (unchecked((uint)tag))
        {
            case (100u << 16) | 1u: return channels == 1 ? new int[] { 2 } : null; // Mono
            case (101u << 16) | 2u: return channels == 2 ? new int[] { 0, 1 } : null; // Stereo
            case (113u << 16) | 3u: return channels == 3 ? new int[] { 2, 0, 1 } : null; // MPEG 3.0 B
            case (116u << 16) | 4u: return channels == 4 ? new int[] { 2, 0, 1, 6 } : null; // MPEG 4.0 B
            case (120u << 16) | 5u: return channels == 5 ? new int[] { 2, 0, 1, 4, 5 } : null; // MPEG 5.0 D
            case (124u << 16) | 6u: return channels == 6 ? new int[] { 2, 0, 1, 4, 5, 3 } : null; // MPEG 5.1 D
            case (142u << 16) | 7u: return channels == 7 ? new int[] { 2, 0, 1, 4, 5, 6, 3 } : null; // AAC 6.1
            case (127u << 16) | 8u: return channels == 8 ? new int[] { 2, 7, 8, 0, 1, 4, 5, 3 } : null; // MPEG 7.1 B
            default: return null;
        }
    }

    // dwChannelMask for WAVEFORMATEXTENSIBLE. Public baseline API retained.
    public static int ChannelMask(int channels)
    {
        if (channels == 1) return 0x4;
        if (channels == 2) return 0x3;
        int m = 0;
        for (int i = 0; i < channels; i++) m |= RoleBit(Roles[channels - 1][i]);
        return m;
    }

    private static int ChannelMask(int channels, int[] roles)
    {
        if (channels <= 2 || roles == null) return ChannelMask(channels);
        int m = 0;
        for (int i = 0; i < channels; i++) m |= RoleBit(roles[i]);
        return m;
    }

    // Stream channel indices sorted into Windows channel order (ascending speaker bit).
    private static int[] MakeOrder(int channels, int[] roles)
    {
        if (roles == null) roles = Roles[channels - 1];
        int[] ord = new int[channels];
        for (int i = 0; i < channels; i++) ord[i] = i;
        for (int i = 1; i < channels; i++)
        {
            int v = ord[i], j = i - 1;
            while (j >= 0 && RoleBit(roles[ord[j]]) > RoleBit(roles[v])) { ord[j + 1] = ord[j]; j--; }
            ord[j + 1] = v;
        }
        return ord;
    }

    private static void MakeDownmix(
		int channels, int[] roles,
		out double[] gl, out double[] gr)
	{
		if (roles == null)
			roles = Roles[channels - 1];

		gl = new double[channels];
		gr = new double[channels];

		const double h = 0.70710678118654752;

		double sl = 0, sr = 0;

		for (int i = 0; i < channels; i++)
		{
			double l = 0, r = 0;

			switch (roles[i])
			{
				case 0:  l = 1.0; break; // FL
				case 1:  r = 1.0; break; // FR

				case 2:  l = h; r = h; break; // FC

				case 4:  // Back left
				case 7:  // Front left of center
				case 9:  // Side left
				case 12: // Top-front left
				case 15: // Top-back left
					l = h;
					break;

				case 5:  // Back right
				case 8:  // Front right of center
				case 10: // Side right
				case 14: // Top-front right
				case 17: // Top-back right
					r = h;
					break;

				case 6:  // Back center
				case 11: // Top-center surround
				case 16: // Top-back center
					l = 0.5;
					r = 0.5;
					break;

				case 13: // Top-front center
					l = h;
					r = h;
					break;

				case 3:  // LFE
					break; // Deliberately dropped

				default:
					throw new InvalidDataException(
						"Unsupported channel role in downmix: " + roles[i]);
			}

			gl[i] = l;
			gr[i] = r;

			sl += l;
			sr += r;
		}

		// Prevent excessive gain when several channels contribute to one side.
		double scale = 1.0 / Math.Max(1.0, Math.Max(sl, sr));

		for (int i = 0; i < channels; i++)
		{
			gl[i] *= scale;
			gr[i] *= scale;
		}
	}

    // 16-bit PCM, mono/stereo (3-8 channels downmixed to stereo). Used as a fallback.
    public static string Decode(string path, out byte[] pcm, out int channels, out int sampleRate)
    {
        int bits, mask;
        return Run(path, false, out pcm, out channels, out sampleRate, out bits, out mask);
    }

    // Bit-exact rendition: the stream's own channels and bit depth. 16-bit -> 16, 20/24-bit -> packed 24-bit
    // (20-bit left-justified), 32-bit -> 32. Channels are in Windows order; channelMask is for WAVEFORMATEXTENSIBLE.
    public static string DecodeNative(string path, out byte[] pcm, out int channels, out int sampleRate, out int bitsPerSample, out int channelMask)
    {
        return Run(path, true, out pcm, out channels, out sampleRate, out bitsPerSample, out channelMask);
    }

    // ---- Lightweight container probe (library scans and playback routing) ----
    // Reads only container headers: the CAF 'desc' chunk, or the MP4 'moov' track list.
    // No sample tables or fragments are loaded. True only for a file whose audio is ALAC and,
    // for MP4-family files, that has no video track. Results are cached per path/size/timestamp.
    private static readonly Dictionary<string, bool> ProbeCache = new Dictionary<string, bool>();

    public static bool IsAlacContainer(string path)
    {
        try
        {
            FileInfo fi = new FileInfo(path);
            if (!fi.Exists || fi.Length < 16) return false;
            string key = fi.FullName + "|" + fi.Length + "|" + fi.LastWriteTimeUtc.Ticks;
            bool cached;
            lock (ProbeCache) { if (ProbeCache.TryGetValue(key, out cached)) return cached; }
            bool result;
            using (FileStream fs = new FileStream(fi.FullName, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
            {
                byte[] magic = ReadAt(fs, 0, 8);
                result = (BinaryRead.Tag(magic, 0) == "caff") ? ProbeCafAlac(fs) : ProbeMp4Alac(fs);
            }
            lock (ProbeCache) { if (ProbeCache.Count > 4096) ProbeCache.Clear(); ProbeCache[key] = result; }
            return result;
        }
        catch { return false; }
    }

    private static bool ProbeCafAlac(FileStream fs)
    {
        long len = fs.Length, pos = 8;
        for (int guard = 0; guard < 64 && pos + 12 <= len; guard++)
        {
            byte[] ch = ReadAt(fs, pos, 12);
            string type = BinaryRead.Tag(ch, 0);
            long size = BE64(ch, 4);
            if (type == "desc")
            {
                if (size < 32 || pos + 24 > len) return false;
                byte[] d = ReadAt(fs, pos + 12, 12);
                return BinaryRead.Tag(d, 8) == "alac";
            }
            if (size < 0 || size > len - pos - 12) return false;
            pos += 12 + size;
        }
        return false;
    }

    private static bool ProbeMp4Alac(FileStream fs)
    {
        long len = fs.Length, pos = 0;
        byte[] h = new byte[16];
        byte[] moov = null;
        int moovHdr = 8;
        while (pos + 8 <= len)
        {
            fs.Position = pos;
            if (fs.Read(h, 0, 8) != 8) break;
            long size = BinaryRead.BE32(h, 0);
            string type = BinaryRead.Tag(h, 4);
            int hdr = 8;
            if (size == 1)
            {
                if (fs.Read(h, 8, 8) != 8) break;
                size = BE64(h, 8); hdr = 16;
            }
            else if (size == 0) size = len - pos;
            if (size < hdr) break;
            if (pos + size > len) size = len - pos;
            if (type == "moov")
            {
                if (size > 64L * 1024 * 1024) return false;
                moov = ReadAt(fs, pos, size);
                moovHdr = hdr;
                break;
            }
            pos += size;
        }
        if (moov == null) return false;
        byte[] expanded = ExpandCompressedMoov(moov);
        if (expanded == null) return false;
        if (!object.ReferenceEquals(expanded, moov)) { moov = expanded; moovHdr = 8; }

        bool alac = false;
        foreach (int[] trak in Children(moov, moovHdr, moov.Length, "trak"))
        {
            int mdS, mdE, hdS, hdE, mnS, mnE, sbS, sbE, sdS, sdE;
            if (!First(moov, trak[0], trak[1], "mdia", out mdS, out mdE)) continue;
            // A video track means this is a video file; it stays with the video player.
            if (First(moov, mdS, mdE, "hdlr", out hdS, out hdE) && hdE - hdS >= 12 && BinaryRead.Tag(moov, hdS + 8) == "vide")
                return false;
            if (alac) continue;
            if (!First(moov, mdS, mdE, "minf", out mnS, out mnE)) continue;
            if (!First(moov, mnS, mnE, "stbl", out sbS, out sbE)) continue;
            if (!First(moov, sbS, sbE, "stsd", out sdS, out sdE)) continue;
            string et; int eb, en;
            if (Header(moov, sdS + 8, sdE, out et, out eb, out en) && et == "alac") alac = true;
        }
        return alac;
    }

    private static string Run(string path, bool exact, out byte[] pcm, out int channels, out int sampleRate, out int bits, out int mask)
    {
        pcm = null; channels = 0; sampleRate = 0; bits = 0; mask = 0;
        try { return DecodeCore(path, exact, out pcm, out channels, out sampleRate, out bits, out mask); }
        catch (OutOfMemoryException) { pcm = null; channels = 0; sampleRate = 0; bits = 0; mask = 0; return "decoded audio is too large for in-memory playback"; }
        catch (EndOfStreamException) { pcm = null; channels = 0; sampleRate = 0; bits = 0; mask = 0; return "ALAC: truncated container data"; }
        catch (Exception ex) { pcm = null; channels = 0; sampleRate = 0; bits = 0; mask = 0; return "ALAC: " + ex.Message; }
    }

    private static bool ReadPacket(FileStream fs, AlacTrack tr, int idx, ref byte[] pkt, out int size)
    {
        long offset = tr.Offsets[idx];
        size = tr.Sizes[idx];
        if (size <= 0 || offset < 0 || offset > fs.Length || size > fs.Length - offset)
            return false;
        if (size > pkt.Length) pkt = new byte[size];
        fs.Position = offset;
        int got = 0;
        while (got < size)
        {
            int r = fs.Read(pkt, got, size - got);
            if (r <= 0) break;
            got += r;
        }
        return got == size;
    }

    private static string DecodeCore(string path, bool exact, out byte[] pcm, out int channels, out int sampleRate, out int bits, out int mask)
    {
        pcm = null; channels = 0; sampleRate = 0; bits = 0; mask = 0;
        using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite, 65536))
        {
            if (fs.Length < 16) return "NOT_ALAC";
            byte[] magic = ReadAt(fs, 0, 8);
            AlacTrack tr;
            string pe = (BinaryRead.Tag(magic, 0) == "caff") ? ParseCaf(fs, out tr) : ParseMp4(fs, out tr);
            if (pe != null) return pe;
            if (tr == null || tr.Cookie == null || tr.Offsets.Count == 0)
                return "ALAC: no audio packets";

            byte[] k = tr.Cookie;
            AlacCfg c = new AlacCfg();
			c.StrictRice = tr.IsCaf;
            c.FrameLength = (int)BinaryRead.BE32(k, 0);
            int compat = k[4];
            c.BitDepth = k[5]; c.Pb = k[6]; c.Mb = k[7]; c.Kb = k[8];
            c.Channels = k[9]; c.MaxRun = BinaryRead.BE16(k, 10);
            c.SampleRate = (int)BinaryRead.BE32(k, 20);
            if (c.SampleRate <= 0) c.SampleRate = tr.SampleRate;
            if (c.Channels <= 0) c.Channels = tr.Channels;
            if (compat != 0) return "unsupported ALAC version";
            if (c.FrameLength < 1 || c.FrameLength > 65536) return "bad ALAC frame length";
            if (c.BitDepth != 16 && c.BitDepth != 20 && c.BitDepth != 24 && c.BitDepth != 32) return "unsupported ALAC bit depth " + c.BitDepth;
            if (c.Channels < 1 || c.Channels > 8) return "unsupported ALAC channel count " + c.Channels;
            if (c.SampleRate < 1 || c.SampleRate > 768000) return "bad ALAC sample rate";
            if (c.Kb < 1 || c.Kb > 30) return "bad ALAC parameters";

            int outBits = exact ? (c.BitDepth == 16 ? 16 : (c.BitDepth == 32 ? 32 : 24)) : 16;
            int outCh = exact ? c.Channels : (c.Channels == 1 ? 1 : 2);
            int frameBytes = outCh * (outBits / 8);
            int[] layoutRoles = tr.ChannelRoles != null
				? tr.ChannelRoles
				: LayoutRoles(c.Channels, tr.LayoutTag);
            double[] gl = null, gr = null;
            int[] order = null;
            if (c.Channels > 2)
            {
                if (exact) order = MakeOrder(c.Channels, layoutRoles);
                else MakeDownmix(c.Channels, layoutRoles, out gl, out gr);
            }

            int fl = c.FrameLength;
            AlacWork w = null;
            AlacWork64 w64 = null;
            if (c.BitDepth == 32)
            {
                w64 = new AlacWork64();
                w64.U = new long[fl]; w64.V = new long[fl]; w64.Pred = new long[fl]; w64.Shift = new long[fl * 2];
                w64.Chan = new long[c.Channels][];
                for (int i = 0; i < c.Channels; i++) w64.Chan[i] = new long[fl];
            }
            else
            {
                w = new AlacWork();
                w.U = new int[fl]; w.V = new int[fl]; w.Pred = new int[fl]; w.Shift = new int[fl * 2];
                w.Chan = new int[c.Channels][];
                for (int i = 0; i < c.Channels; i++) w.Chan[i] = new int[fl];
            }

            byte[] outBuf = new byte[fl * frameBytes];
            byte[] pkt = new byte[65536];
            int n = tr.Offsets.Count;
            if (n <= 0 || tr.Sizes.Count != n) return "ALAC: invalid packet index";
            if (tr.IsCaf && tr.PacketFrameCounts.Count != n)
                return "ALAC: CAF packet frame-count table is incomplete";

            // Probe the final packet to determine its actual decoded frame count.
            int lastFrames = fl;
            {
                int sz;
                if (ReadPacket(fs, tr, n - 1, ref pkt, out sz))
                {
                    int fr;
                    string probeError = (w64 != null)
                        ? DecodePacket32(new AlacBits(pkt, 0, sz), c, w64, out fr)
                        : DecodePacket(new AlacBits(pkt, 0, sz), c, w, out fr);
                    if (probeError == null && fr > 0) lastFrames = fr;
                    else if (tr.IsCaf) return probeError ?? "ALAC: invalid final CAF packet";
                }
                else if (tr.IsCaf) return "ALAC: CAF packet data is truncated";
            }

            if (tr.IsCaf && tr.HasPacketTable && tr.PacketFrameCounts.Count == n &&
                lastFrames > 0 && lastFrames < tr.PacketFrameCounts[n - 1])
            {
                long tableSum = 0;
                for (int i = 0; i < n; i++) tableSum += tr.PacketFrameCounts[i];
                long newSum = tableSum - (tr.PacketFrameCounts[n - 1] - lastFrames);
                tr.PacketFrameCounts[n - 1] = lastFrames;
                long maxValid = newSum - tr.PrimingFrames;
                if (maxValid > 0)
                {
                    if (tr.ValidFrames > maxValid) tr.ValidFrames = maxValid;
                    tr.RemainderFrames = maxValid - tr.ValidFrames;
                }
            }

            long decodedFrameLimit = ((long)(n - 1) * fl) + lastFrames;
            if (tr.PacketFrameCounts.Count == n)
            {
                decodedFrameLimit = 0;
                for (int i = 0; i < tr.PacketFrameCounts.Count; i++)
                    decodedFrameLimit += tr.PacketFrameCounts[i];
            }

            long trimStart = tr.HasPacketTable ? tr.PrimingFrames : 0;
            long trimEnd = tr.HasPacketTable ? tr.RemainderFrames : 0;
            long expectedValid = tr.HasPacketTable ? tr.ValidFrames : -1;
            if (tr.HasPacketTable)
            {
                if (trimStart > decodedFrameLimit || trimEnd > decodedFrameLimit - trimStart)
                    return "ALAC: CAF priming/remainder frames exceed decoded duration";
                if (expectedValid != decodedFrameLimit - trimStart - trimEnd)
                    return "ALAC: CAF packet-table frame counts do not match decoded packet duration";
            }
            else if (tr.HasMp4Edit && tr.Mp4PrimingFrames <= decodedFrameLimit && tr.Mp4ValidFrames > 0)
            {
                // elst durations are stored in movie-timescale ticks (often 1/1000 s), so the
                // valid length is only accurate to about one tick. Within that tolerance the
                // sample table is authoritative and no real audio is trimmed off the end.
                // A range that does not fit the decoded audio preserves the legacy output.
                long avail = decodedFrameLimit - tr.Mp4PrimingFrames;
                long valid = tr.Mp4ValidFrames;
                long editDiff = valid - avail;
                if (editDiff < 0) editDiff = -editDiff;
                if (editDiff <= tr.Mp4TailTolerance) valid = avail;
                if (valid > 0 && valid <= avail)
                {
                    trimStart = tr.Mp4PrimingFrames;
                    expectedValid = valid;
                    trimEnd = avail - valid;
                }
            }

            long outputFrameLimit = (tr.HasPacketTable || (tr.HasMp4Edit && expectedValid > 0))
                ? expectedValid : decodedFrameLimit;
            if (outputFrameLimit <= 0 || outputFrameLimit > (Int32.MaxValue - 64L) / frameBytes)
                return "decoded audio is too large for in-memory playback";
            byte[] buf = new byte[checked((int)(outputFrameLimit * frameBytes))];
            long wpos = 0, decodedFrames = 0;
            int failures = 0;

            for (int idx = 0; idx < n; idx++)
            {
                int size;
                if (!ReadPacket(fs, tr, idx, ref pkt, out size))
                {
                    if (tr.IsCaf) return "ALAC: CAF packet data is truncated";
                    break; // preserve existing MP4 partial-read behavior
                }

                int frames;
                string err = (w64 != null)
                    ? DecodePacket32(new AlacBits(pkt, 0, size), c, w64, out frames)
                    : DecodePacket(new AlacBits(pkt, 0, size), c, w, out frames);
                if (err != null)
                {
                    if (tr.IsCaf || wpos == 0) return err;
                    if (++failures > 64) return err;
                    frames = fl; // retain existing MP4 silence-concealment behavior
                    Array.Clear(outBuf, 0, outBuf.Length);
                }
                else
                {
                    int nbytes;
                    if (w64 != null)
                    {
                        nbytes = exact
                            ? ConvertExact32(c, w64, frames, outBits, order, outBuf)
                            : Convert32(c, w64, frames, outCh, gl, gr, outBuf);
                    }
                    else
                    {
                        nbytes = exact
                            ? ConvertExact(c, w, frames, outBits, order, outBuf)
                            : Convert(c, w, frames, outCh, gl, gr, outBuf);
                    }
                    if (nbytes != frames * frameBytes)
                        return "ALAC: decoded packet byte count is inconsistent";
                }

                if (tr.PacketFrameCounts.Count == n && frames != tr.PacketFrameCounts[idx])
                    return "ALAC: decoded packet frame count differs from CAF packet table";

                long packetStart = decodedFrames;
                long packetEnd = packetStart + frames;
                long keepStart = Math.Max(packetStart, trimStart);
                long keepEnd = Math.Min(packetEnd, decodedFrameLimit - trimEnd);
                if (keepEnd > keepStart)
                {
                    int sourceOffset = checked((int)((keepStart - packetStart) * frameBytes));
                    int copyBytes = checked((int)((keepEnd - keepStart) * frameBytes));
                    if (wpos + copyBytes > buf.Length)
                    {
                        if (tr.IsCaf) return "ALAC: decoded CAF frames exceed expected output length";
                        break;
                    }
                    Buffer.BlockCopy(outBuf, sourceOffset, buf, (int)wpos, copyBytes);
                    wpos += copyBytes;
                }
                decodedFrames = packetEnd;
            }

            if (tr.IsCaf)
            {
                if (decodedFrames != decodedFrameLimit)
                    return "ALAC: decoded CAF packet duration differs from packet table";
                if (wpos != buf.Length)
                    return "ALAC: decoded frame count differs from expected CAF output length";
            }
            else if (wpos < buf.Length)
            {
                Array.Resize(ref buf, (int)wpos);
            }
            if (wpos == 0) return "ALAC: no audio decoded";

            pcm = buf;
            channels = outCh;
            sampleRate = c.SampleRate;
            bits = outBits;
            mask = (exact && c.Channels > 2) ? ChannelMask(c.Channels, layoutRoles) : (outCh == 1 ? 0x4 : 0x3);
            return null;
        }
    }

    // ---- 32-bit ALAC path: 64-bit predictor/residual intermediates ----
    // A 32-bit stereo element uses a 33-bit coded residual width. Keep this path
    // separate so the established 16/20/24-bit decoder remains unchanged.
    private static long SignExtend64(long value, int bits)
    {
        int shift = 64 - bits;
        return (value << shift) >> shift;
    }

    private static string DecodePacket32(AlacBits br, AlacCfg c, AlacWork64 w, out int frames)
    {
        frames = 0;
        int ci = 0;
        long[] mixU = w.U, mixV = w.V, pred = w.Pred, shiftBuf = w.Shift;
        while (true)
        {
            if (br.Overrun || br.Pos + 3 > (long)brEndBytes(br) * 8) return "truncated ALAC packet";
            int tag = (int)br.Read(3);
            if (tag == ID_END) break;
            if (tag == ID_FIL)
            {
                int cnt = (int)br.Read(4);
                if (cnt == 15) cnt += (int)br.Read(8) - 1;
                if (cnt < 0) return "bad ALAC fill length";
                br.Skip(cnt * 8L);
                if (br.Overrun) return "truncated ALAC fill element";
                continue;
            }
            if (tag == ID_DSE)
            {
                br.Read(4);
                int align = (int)br.Read(1);
                int cnt = (int)br.Read(8);
                if (cnt == 255) cnt += (int)br.Read(8);
                if (align != 0) br.Align();
                br.Skip(cnt * 8L);
                if (br.Overrun) return "truncated ALAC data element";
                continue;
            }
            if (tag != ID_SCE && tag != ID_LFE && tag != ID_CPE) return "unsupported ALAC element " + tag;

            bool stereo = tag == ID_CPE;
            int need = stereo ? 2 : 1;
            if (ci + need > c.Channels) return "ALAC packet has more channels than declared";
            br.Read(4);
            if (br.Read(12) != 0) return "bad ALAC element header";
            int hb = (int)br.Read(4);
            int partial = hb >> 3;
            int bytesShifted = (hb >> 1) & 3;
            if (bytesShifted == 3) return "bad ALAC shift";
            int escape = hb & 1;
            int shift = bytesShifted * 8;
            int chanBits = c.BitDepth - shift + (stereo ? 1 : 0);
            if (chanBits < 1 || chanBits > 33) return "invalid 32-bit ALAC coded width";
            int numSamples = c.FrameLength;
            if (partial != 0)
            {
                long ns = ((long)br.Read(16) << 16) | br.Read(16);
                if (ns < 1 || ns > c.FrameLength) return "bad ALAC partial frame length";
                numSamples = (int)ns;
            }

            int mixBits = 0, mixRes = 0;
            long shiftPos = -1;
            if (escape == 0)
            {
                int modeU, denU, pbU, numU, modeV = 0, denV = 0, pbV = 0, numV = 0;
                short[] coefU = new short[32], coefV = new short[32];
                mixBits = (int)br.Read(8); mixRes = unchecked((sbyte)br.Read(8));
                if (!stereo) { mixBits = 0; mixRes = 0; }
                int h = (int)br.Read(8); modeU = h >> 4; denU = h & 15;
                h = (int)br.Read(8); pbU = h >> 5; numU = h & 31;
                for (int i = 0; i < numU; i++) coefU[i] = unchecked((short)br.Read(16));
                if (stereo)
                {
                    h = (int)br.Read(8); modeV = h >> 4; denV = h & 15;
                    h = (int)br.Read(8); pbV = h >> 5; numV = h & 31;
                    for (int i = 0; i < numV; i++) coefV[i] = unchecked((short)br.Read(16));
                }
                if (bytesShifted != 0)
                {
                    shiftPos = br.Pos;
                    br.Skip((long)shift * need * numSamples);
                }
                if (br.Overrun) return "truncated ALAC predictor header";

                string e = Dyn64(br, c, pbU, pred, numSamples, chanBits);
                if (e != null) return e;
                if (modeU == 0) Unpc64(pred, mixU, numSamples, coefU, numU, chanBits, denU);
                else
                {
                    Unpc64(pred, pred, numSamples, null, 31, chanBits, 0);
                    Unpc64(pred, mixU, numSamples, coefU, numU, chanBits, denU);
                }
                if (stereo)
                {
                    e = Dyn64(br, c, pbV, pred, numSamples, chanBits);
                    if (e != null) return e;
                    if (modeV == 0) Unpc64(pred, mixV, numSamples, coefV, numV, chanBits, denV);
                    else
                    {
                        Unpc64(pred, pred, numSamples, null, 31, chanBits, 0);
                        Unpc64(pred, mixV, numSamples, coefV, numV, chanBits, denV);
                    }
                }
            }
            else
            {
                bytesShifted = 0; shift = 0; mixBits = 0; mixRes = 0;
                chanBits = c.BitDepth;
                for (int i = 0; i < numSamples; i++)
                {
                    mixU[i] = unchecked((int)br.Read(32));
                    if (stereo) mixV[i] = unchecked((int)br.Read(32));
                }
            }
            if (br.Overrun) return "truncated ALAC packet";

            if (bytesShifted != 0)
            {
                AlacBits sb = br.Fork(shiftPos);
                int total = numSamples * need;
                for (int i = 0; i < total; i++) shiftBuf[i] = (long)sb.Read(shift);
                if (sb.Overrun) return "truncated ALAC shifted-byte data";
            }

            long[] oa = w.Chan[ci];
            long[] ob = stereo ? w.Chan[ci + 1] : null;
            for (int i = 0; i < numSamples; i++)
            {
                if (stereo)
                {
                    long l, r;
                    if (mixRes != 0)
                    {
                        l = mixU[i] + mixV[i] - (((long)mixRes * mixV[i]) >> mixBits);
                        r = l - mixV[i];
                    }
                    else { l = mixU[i]; r = mixV[i]; }
                    if (bytesShifted != 0)
                    {
                        l = (l << shift) | shiftBuf[i * 2];
                        r = (r << shift) | shiftBuf[i * 2 + 1];
                    }
                    oa[i] = SignExtend64(l, 32);
                    ob[i] = SignExtend64(r, 32);
                }
                else
                {
                    long l = mixU[i];
                    if (bytesShifted != 0) l = (l << shift) | shiftBuf[i];
                    oa[i] = SignExtend64(l, 32);
                }
            }
            if (frames == 0) frames = numSamples;
            else if (frames != numSamples) return "ALAC: sample count mismatch between elements";
            ci += need;
            if (ci >= c.Channels) break; // preserve existing files that omit the optional END tag
        }
        if (ci != c.Channels) return "ALAC packet has fewer channels than declared";
        return null;
    }

    // Packet-local byte end is exposed by the bit reader to validate every read.
    private static int brEndBytes(AlacBits br) { return br.EndBytes; }

    private static string Dyn64(AlacBits br, AlacCfg c, int pbFactor, long[] outp, int samples, int maxBits)
    {
        uint pb = (uint)((pbFactor * c.Pb) / 4);
        uint mb = (uint)c.Mb;
        int kb = c.Kb;
        uint wb = (1u << kb) - 1;
        ulong zmode = 0;
        int i = 0;
        while (i < samples)
        {
            if (br.Overrun) return "truncated ALAC data";
            uint m = mb >> 9;
            int k = 31 - Clz(m + 3);
            if (k > kb) k = kb;
            ulong n = GetCode64(br, ((1UL << k) - 1UL), k, maxBits);
            ulong nd = n + zmode;
            long delta = (long)((nd + 1UL) >> 1);
            if ((nd & 1UL) != 0) delta = -delta;
            outp[i++] = delta;
            if (nd > 0xFFFFUL) mb = 0xFFFF;
            else mb = unchecked((uint)((ulong)pb * nd + mb - (((ulong)pb * mb) >> 9)));
            zmode = 0;
            if (((mb << 2) < 512) && (i < samples))
            {
                int kz = Clz(mb) - 24 + (int)((mb + 16) >> 6);
                if (kz < 1) kz = 1;
                uint mz = ((1u << kz) - 1) & wb;
                ulong run = GetCode64(br, mz, kz, 16);
                if (run > (ulong)(samples - i)) return "invalid ALAC zero-run length";
                for (ulong j = 0; j < run; j++) outp[i++] = 0;
                if (run < 0xFFFFUL) zmode = 1;
                mb = 0;
            }
        }
        return br.Overrun ? "truncated ALAC data" : null;
    }

    private static ulong GetCode64(AlacBits br, ulong m, int k, int maxBits)
    {
        uint win = br.Peek(9);
        int pre = 0;
        while (pre < 9 && ((win >> (8 - pre)) & 1) != 0) pre++;
        if (pre >= 9) { br.Skip(9); return br.Read64(maxBits); }
        br.Skip(pre + 1);
        uint v = br.Peek(k);
        if (v > 1) { br.Skip(k); return (ulong)pre * m + v - 1UL; }
        br.Skip(k - 1);
        return (ulong)pre * m;
    }

    private static void Unpc64(long[] pc1, long[] outp, int num, short[] coefs, int numActive, int chanBits, int denShift)
    {
        int chanShift = 64 - chanBits;
        long denHalf = denShift > 0 ? (1L << (denShift - 1)) : 0;
        outp[0] = SignExtend64(pc1[0], chanBits);
        if (numActive == 0)
        {
            if (num > 1 && !object.ReferenceEquals(pc1, outp)) Array.Copy(pc1, 1, outp, 1, num - 1);
            return;
        }
        if (numActive == 31)
        {
            for (int j = 1; j < num; j++) outp[j] = SignExtend64(pc1[j] + outp[j - 1], chanBits);
            return;
        }
        for (int j = 1; j <= numActive && j < num; j++)
            outp[j] = SignExtend64(pc1[j] + outp[j - 1], chanBits);
        int lim = numActive + 1;
        for (int j = lim; j < num; j++)
        {
            long top = outp[j - lim];
            int pin = j - 1;
            long sum1 = 0;
            for (int k = 0; k < numActive; k++) sum1 += (long)coefs[k] * (outp[pin - k] - top);
            long del = pc1[j], del0 = del;
            int sg = del > 0 ? 1 : (del < 0 ? -1 : 0);
            long value = del + top + ((sum1 + denHalf) >> denShift);
            outp[j] = SignExtend64(value, chanBits);
            if (sg > 0)
            {
                for (int k = numActive - 1; k >= 0; k--)
                {
                    long dd = top - outp[pin - k];
                    int sgn = dd > 0 ? 1 : (dd < 0 ? -1 : 0);
                    coefs[k] = (short)(coefs[k] - sgn);
                    del0 -= (long)(numActive - k) * ((sgn * dd) >> denShift);
                    if (del0 <= 0) break;
                }
            }
            else if (sg < 0)
            {
                for (int k = numActive - 1; k >= 0; k--)
                {
                    long dd = top - outp[pin - k];
                    int sgn = dd > 0 ? 1 : (dd < 0 ? -1 : 0);
                    coefs[k] = (short)(coefs[k] + sgn);
                    del0 -= (long)(numActive - k) * ((-sgn * dd) >> denShift);
                    if (del0 >= 0) break;
                }
            }
        }
    }

    private static int ConvertExact32(AlacCfg c, AlacWork64 w, int frames, int outBits, int[] order, byte[] outBuf)
    {
        int o = 0;
        for (int i = 0; i < frames; i++)
            for (int j = 0; j < c.Channels; j++)
            {
                long value = w.Chan[order == null ? j : order[j]][i];
                if (value < Int32.MinValue || value > Int32.MaxValue) throw new InvalidDataException("32-bit ALAC output sample overflow");
                int v = (int)value;
                outBuf[o++] = (byte)v; outBuf[o++] = (byte)(v >> 8); outBuf[o++] = (byte)(v >> 16); outBuf[o++] = (byte)(v >> 24);
            }
        return o;
    }

    private static int Convert32(AlacCfg c, AlacWork64 w, int frames, int outCh, double[] gl, double[] gr, byte[] outBuf)
    {
        int o = 0;
        if (c.Channels <= 2)
        {
            for (int i = 0; i < frames; i++)
                for (int ch = 0; ch < c.Channels; ch++)
                {
                    long sample = w.Chan[ch][i];
                    long q = (sample + 32768L) >> 16;
                    if (q > 32767) q = 32767; else if (q < -32768) q = -32768;
                    short v = (short)q;
                    outBuf[o++] = (byte)v; outBuf[o++] = (byte)(v >> 8);
                }
            return o;
        }
        for (int i = 0; i < frames; i++)
        {
            double l = 0, r = 0;
            for (int ch = 0; ch < c.Channels; ch++)
            {
                double v = w.Chan[ch][i];
                l += gl[ch] * v; r += gr[ch] * v;
            }
            long ql = (long)Math.Round(l / 65536.0), qr = (long)Math.Round(r / 65536.0);
            if (ql > 32767) ql = 32767; else if (ql < -32768) ql = -32768;
            if (qr > 32767) qr = 32767; else if (qr < -32768) qr = -32768;
            outBuf[o++] = (byte)ql; outBuf[o++] = (byte)(ql >> 8);
            outBuf[o++] = (byte)qr; outBuf[o++] = (byte)(qr >> 8);
        }
        return o;
    }

    // ---- packet / element decoding ----
    private static string DecodePacket(AlacBits br, AlacCfg c, AlacWork w, out int frames)
    {
        frames = 0;
        int ci = 0;
        int[] mixU = w.U, mixV = w.V, pred = w.Pred, shiftBuf = w.Shift;
        while (true)
        {
            if (br.Overrun) return "truncated ALAC packet";
            int tag = (int)br.Read(3);
            if (tag == ID_END) break;
            if (tag == ID_FIL)
            {
                int cnt = (int)br.Read(4);
                if (cnt == 15) cnt += (int)br.Read(8) - 1;
                br.Skip(cnt * 8L);
                continue;
            }
            if (tag == ID_DSE)
            {
                br.Read(4);
                int align = (int)br.Read(1);
                int cnt = (int)br.Read(8);
                if (cnt == 255) cnt += (int)br.Read(8);
                if (align != 0) br.Align();
                br.Skip(cnt * 8L);
                continue;
            }
            if (tag != ID_SCE && tag != ID_LFE && tag != ID_CPE) return "unsupported ALAC element " + tag;

            bool stereo = tag == ID_CPE;
            int need = stereo ? 2 : 1;
            if (ci + need > c.Channels) return "ALAC packet has more channels than declared";
            br.Read(4);                                          // element instance tag
            if (br.Read(12) != 0) return "bad ALAC element header";
            int hb = (int)br.Read(4);
            int partial = hb >> 3;
            int bytesShifted = (hb >> 1) & 3;
            if (bytesShifted == 3) return "bad ALAC shift";
            int escape = hb & 1;
            int shift = bytesShifted * 8;
            int chanBits = c.BitDepth - shift + (stereo ? 1 : 0);
            int numSamples = c.FrameLength;
            if (partial != 0)
            {
                long ns = ((long)br.Read(16) << 16) | br.Read(16);
                if (ns < 1 || ns > c.FrameLength) return "bad ALAC partial frame length";
                numSamples = (int)ns;
            }

            int mixBits = 0, mixRes = 0;
            long shiftPos = -1;
            if (escape == 0)
            {
                int modeU, denU, pbU, numU, modeV = 0, denV = 0, pbV = 0, numV = 0;
                short[] coefU = new short[32], coefV = new short[32];
                mixBits = (int)br.Read(8); mixRes = unchecked((sbyte)br.Read(8));   // present for mono too (ignored there)
                if (!stereo) { mixBits = 0; mixRes = 0; }
                int h = (int)br.Read(8); modeU = h >> 4; denU = h & 15;
                h = (int)br.Read(8); pbU = h >> 5; numU = h & 31;
                for (int i = 0; i < numU; i++) coefU[i] = unchecked((short)br.Read(16));
                if (stereo)
                {
                    h = (int)br.Read(8); modeV = h >> 4; denV = h & 15;
                    h = (int)br.Read(8); pbV = h >> 5; numV = h & 31;
                    for (int i = 0; i < numV; i++) coefV[i] = unchecked((short)br.Read(16));
                }
                if (bytesShifted != 0)
                {
                    shiftPos = br.Pos;
                    br.Skip((long)shift * need * numSamples);
                }

                string e = Dyn(br, c, pbU, pred, numSamples, chanBits);
                if (e != null) return e;
                if (modeU == 0) Unpc(pred, mixU, numSamples, coefU, numU, chanBits, denU);
                else
                {
                    Unpc(pred, pred, numSamples, null, 31, chanBits, 0);
                    Unpc(pred, mixU, numSamples, coefU, numU, chanBits, denU);
                }
                if (stereo)
                {
                    e = Dyn(br, c, pbV, pred, numSamples, chanBits);
                    if (e != null) return e;
                    if (modeV == 0) Unpc(pred, mixV, numSamples, coefV, numV, chanBits, denV);
                    else
                    {
                        Unpc(pred, pred, numSamples, null, 31, chanBits, 0);
                        Unpc(pred, mixV, numSamples, coefV, numV, chanBits, denV);
                    }
                }
            }
            else
            {
                // uncompressed element
                bytesShifted = 0; shift = 0; mixBits = 0; mixRes = 0;
                chanBits = c.BitDepth;
                int sh = 32 - chanBits;
                for (int i = 0; i < numSamples; i++)
                {
                    mixU[i] = ((int)br.Read(chanBits) << sh) >> sh;
                    if (stereo) mixV[i] = ((int)br.Read(chanBits) << sh) >> sh;
                }
            }
            if (br.Overrun) return "truncated ALAC packet";

            if (bytesShifted != 0)
            {
                AlacBits sb = br.Fork(shiftPos);
                int total = numSamples * need;
                for (int i = 0; i < total; i++) shiftBuf[i] = (int)sb.Read(shift);
            }

            // ---- unmix into this element's output channel(s), at the stream's native bit depth ----
            int[] oa = w.Chan[ci];
            int[] ob = stereo ? w.Chan[ci + 1] : null;
            for (int i = 0; i < numSamples; i++)
            {
                if (stereo)
                {
                    int l, r;
                    if (mixRes != 0)
                    {
                        l = mixU[i] + mixV[i] - ((mixRes * mixV[i]) >> mixBits);
                        r = l - mixV[i];
                    }
                    else { l = mixU[i]; r = mixV[i]; }
                    if (bytesShifted != 0)
                    {
                        l = (l << shift) | shiftBuf[i * 2];
                        r = (r << shift) | shiftBuf[i * 2 + 1];
                    }
                    oa[i] = l; ob[i] = r;
                }
                else
                {
                    int l = mixU[i];
                    if (bytesShifted != 0) l = (l << shift) | shiftBuf[i];
                    oa[i] = l;
                }
            }
            if (frames == 0) frames = numSamples;
            else if (frames != numSamples) return "ALAC: sample count mismatch between elements";
            ci += need;
            if (ci >= c.Channels) break;                       // all channels present; the END tag is optional
        }
        if (ci != c.Channels) return "ALAC packet has fewer channels than declared";
        return null;
    }

    // Native-depth channel buffers -> interleaved little-endian PCM at the stream's own depth, no mixing.
    private static int ConvertExact(AlacCfg c, AlacWork w, int frames, int outBits, int[] order, byte[] outBuf)
    {
        int o = 0, chn = c.Channels;
        int up = (c.BitDepth == 20) ? 4 : 0;                       // 20-bit is left-justified into 24-bit
        for (int i = 0; i < frames; i++)
        {
            for (int j = 0; j < chn; j++)
            {
                int v = w.Chan[order == null ? j : order[j]][i];
                if (outBits == 16)
                {
                    outBuf[o++] = (byte)v; outBuf[o++] = (byte)(v >> 8);
                }
                else if (outBits == 24)
                {
                    v <<= up;
                    outBuf[o++] = (byte)v; outBuf[o++] = (byte)(v >> 8); outBuf[o++] = (byte)(v >> 16);
                }
                else
                {
                    outBuf[o++] = (byte)v; outBuf[o++] = (byte)(v >> 8); outBuf[o++] = (byte)(v >> 16); outBuf[o++] = (byte)(v >> 24);
                }
            }
        }
        return o;
    }

    // Native-depth channel buffers -> interleaved 16-bit little-endian PCM (mono, stereo, or stereo downmix).
    private static int Convert(AlacCfg c, AlacWork w, int frames, int outCh, double[] gl, double[] gr, byte[] outBuf)
    {
        int o = 0;
        if (c.Channels <= 2)
        {
            int[] a = w.Chan[0], b = c.Channels == 2 ? w.Chan[1] : null;
            for (int i = 0; i < frames; i++)
            {
                short sl = To16(a[i], c.BitDepth);
                outBuf[o++] = (byte)(sl & 0xFF); outBuf[o++] = (byte)((sl >> 8) & 0xFF);
                if (b != null)
                {
                    short sr = To16(b[i], c.BitDepth);
                    outBuf[o++] = (byte)(sr & 0xFF); outBuf[o++] = (byte)((sr >> 8) & 0xFF);
                }
            }
            return o;
        }
        double div = (double)(1L << (c.BitDepth - 16));
        for (int i = 0; i < frames; i++)
        {
            double l = 0, r = 0;
            for (int ch = 0; ch < c.Channels; ch++)
            {
                double v = w.Chan[ch][i];
                l += gl[ch] * v; r += gr[ch] * v;
            }
            long ql = (long)Math.Round(l / div), qr = (long)Math.Round(r / div);
            if (ql > 32767) ql = 32767; else if (ql < -32768) ql = -32768;
            if (qr > 32767) qr = 32767; else if (qr < -32768) qr = -32768;
            outBuf[o++] = (byte)(ql & 0xFF); outBuf[o++] = (byte)((ql >> 8) & 0xFF);
            outBuf[o++] = (byte)(qr & 0xFF); outBuf[o++] = (byte)((qr >> 8) & 0xFF);
        }
        return o;
    }

    private static short To16(int v, int depth)
    {
        if (depth == 16) return (short)v;
        int down = depth - 16;
        long r = ((long)v + (1L << (down - 1))) >> down;
        if (r > 32767) r = 32767; else if (r < -32768) r = -32768;
        return (short)r;
    }

    private static int Clz(uint x)
    {
        if (x == 0) return 32;
        int n = 0;
        while ((x & 0x80000000u) == 0) { n++; x <<= 1; }
        return n;
    }

    // Adaptive Golomb-Rice decoding of 'samples' residual values.
    private static string Dyn(AlacBits br, AlacCfg c, int pbFactor, int[] outp, int samples, int maxBits)
    {
        uint pb = (uint)((pbFactor * c.Pb) / 4);
        uint mb = (uint)c.Mb;
        int kb = c.Kb;
        uint wb = (1u << kb) - 1;
        uint zmode = 0;
        int i = 0;
        while (i < samples)
        {
            if (br.Overrun) return "truncated ALAC data";
            uint m = mb >> 9;
            int k = 31 - Clz(m + 3);
            if (k > kb) k = kb;
            uint n = GetCode(br, (1u << k) - 1, k, maxBits);
            ulong nd = (ulong)n + zmode;
            int del = (int)((nd + 1) >> 1);
            if ((nd & 1) != 0) del = -del;
            outp[i++] = del;
            if (nd > 0xFFFF) mb = 0xFFFF;
            else mb = unchecked(pb * (uint)nd + mb - ((pb * mb) >> 9));
            zmode = 0;
            if (((mb << 2) < 512) && (i < samples))
            {
                // Run of zero samples. The run length is Rice coded with its own parameter,
                // and the running mean is reset to 0 once the run has been consumed.
                int kz = Clz(mb) - 24 + (int)((mb + 16) >> 6);
                if (kz < 1) kz = 1;
                uint mz = ((1u << kz) - 1) & wb;
                uint run = GetCode(br, mz, kz, 16);
                if ((long)i + run > samples) 
				{
					if (c.StrictRice)
						return "invalid ALAC zero-run length";
					run = (uint)(samples - i);
				}
                for (uint j = 0; j < run; j++) outp[i++] = 0;
                if (run < 0xFFFF) zmode = 1;
                mb = 0;
            }
        }
        return null;
    }

    private static uint GetCode(AlacBits br, uint m, int k, int maxBits)
    {
        uint win = br.Peek(9);                               // unary prefix: up to 9 leading ones
        int pre = 0;
        while (pre < 9 && ((win >> (8 - pre)) & 1) != 0) pre++;
        if (pre >= 9) { br.Skip(9); return br.Read(maxBits); }   // escape: raw value
        br.Skip(pre + 1);
        uint v = br.Peek(k);
        if (v > 1) { br.Skip(k); return (uint)pre * m + v - 1; }
        br.Skip(k - 1);
        return (uint)pre * m;
    }

    private static int Sign(int x) { return x > 0 ? 1 : (x < 0 ? -1 : 0); }

    // Inverse of the adaptive FIR predictor.
    private static void Unpc(int[] pc1, int[] outp, int num, short[] coefs, int numActive, int chanBits, int denShift)
    {
        int chanShift = 32 - chanBits;
        int denHalf = denShift > 0 ? (1 << (denShift - 1)) : 0;
        outp[0] = pc1[0];
        if (numActive == 0)
        {
            if (num > 1 && !object.ReferenceEquals(pc1, outp)) Array.Copy(pc1, 1, outp, 1, num - 1);
            return;
        }
        if (numActive == 31)
        {
            for (int j = 1; j < num; j++)
            {
                int d = pc1[j] + outp[j - 1];
                outp[j] = (d << chanShift) >> chanShift;
            }
            return;
        }
        for (int j = 1; j <= numActive && j < num; j++)
        {
            int d = pc1[j] + outp[j - 1];
            outp[j] = (d << chanShift) >> chanShift;
        }
        int lim = numActive + 1;
        for (int j = lim; j < num; j++)
        {
            int top = outp[j - lim];
            int pin = j - 1;
            int sum1 = 0;
            for (int k = 0; k < numActive; k++) sum1 += coefs[k] * (outp[pin - k] - top);
            int del = pc1[j];
            int del0 = del;
            int sg = Sign(del);
            del += top + ((sum1 + denHalf) >> denShift);
            outp[j] = (del << chanShift) >> chanShift;
            if (sg > 0)
            {
                for (int k = numActive - 1; k >= 0; k--)
                {
                    int dd = top - outp[pin - k];
                    int sgn = Sign(dd);
                    coefs[k] = (short)(coefs[k] - sgn);
                    del0 -= (numActive - k) * ((sgn * dd) >> denShift);
                    if (del0 <= 0) break;
                }
            }
            else if (sg < 0)
            {
                for (int k = numActive - 1; k >= 0; k--)
                {
                    int dd = top - outp[pin - k];
                    int sgn = Sign(dd);
                    coefs[k] = (short)(coefs[k] + sgn);
                    del0 -= (numActive - k) * ((-sgn * dd) >> denShift);
                    if (del0 >= 0) break;
                }
            }
        }
    }
}
'@

try {
    if (-not (Test-Path -LiteralPath "$env:WINDIR\System32\mfplay.dll")) {
        throw "Media Foundation MFPlay runtime not found."
    }
    Add-Type -TypeDefinition $mfSource -Language CSharp -ReferencedAssemblies @(
        "System.dll", "System.Drawing.dll", "System.Windows.Forms.dll"
    )
}
catch {
    Write-Host "[ERROR] Could not initialize Media Foundation: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

# Configure only the surround-to-stereo fallback. Defaults reproduce the previous mix.
[OpusMftDecoder]::DownmixCenterGain = [single]$OpusCenterGain
[OpusMftDecoder]::DownmixSurroundGain = [single]$OpusSurroundGain
[OpusMftDecoder]::DownmixBackCenterGain = [single]$OpusBackCenterGain
[OpusMftDecoder]::DownmixLfeGain = [single]$OpusLfeGain
[OpusMftDecoder]::DownmixOutputGain = [single]$OpusDownmixGain

# ---------------------------------------------------------------------------
# Notifications (one reusable tray icon; never blocks playback)
# ---------------------------------------------------------------------------
$global:NotifyIcon = $null

function Show-Notification($title, $text) {
    try {
        if (-not $global:NotifyIcon) {
            $global:NotifyIcon = New-Object System.Windows.Forms.NotifyIcon
            $global:NotifyIcon.Icon = [System.Drawing.SystemIcons]::Information
            $global:NotifyIcon.Visible = $true
        }
        $global:NotifyIcon.BalloonTipTitle = $title
        $global:NotifyIcon.BalloonTipText  = $text
        $global:NotifyIcon.ShowBalloonTip(3000)
    }
    catch { }
}

function Remove-NotifyIcon {
    if ($global:NotifyIcon) {
        try { $global:NotifyIcon.Visible = $false; $global:NotifyIcon.Dispose() } catch { }
        $global:NotifyIcon = $null
    }
}

# ---------------------------------------------------------------------------
# Codec hints and playback helpers
# ---------------------------------------------------------------------------
function Show-CodecHint {
    param([string]$Ext)
    if ($global:CodecHintShown) { return }
    $hint = switch ($Ext) {
        '.opus' { "Opus playback needs the Windows Media Foundation Opus decoder" }
        default { $null }
    }
    if ($hint) {
        $global:CodecHintShown = $true
        Write-Host "  $hint" -ForegroundColor Yellow
    }
}

function Start-VideoPlayback {
    param([string]$Path)
    try {
        $playPath = $Path
        $ext = [System.IO.Path]::GetExtension($Path).ToLowerInvariant()
        Show-CodecHint $ext
        [NativeMfPlayer]::Start($playPath)
    }
    finally {
        if (-not [string]::IsNullOrWhiteSpace($global:VideoTempDir) -and
            (Test-Path -LiteralPath $global:VideoTempDir)) {
            Remove-Item -LiteralPath $global:VideoTempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

# ---------------------------------------------------------------------------
# Video mode
# ---------------------------------------------------------------------------
function Get-MediaFiles {
    param([string[]]$Extensions)
    @(Get-ChildItem -LiteralPath $MediaDir -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { $Extensions -contains $_.Extension.ToLowerInvariant() } |
        Select-Object -ExpandProperty FullName)
}

function Test-NameMatch {
    param([string]$Path, [string]$Query)
    return ([System.IO.Path]::GetFileName($Path).IndexOf($Query, [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
}

function Get-AlacProbeExt { return @('.caf', '.m4a', '.m4b', '.mp4', '.mov') }

function Test-AlacFile {
    param([string]$Path)
    try { return [bool][DirectPcmAudioEngine]::IsAlacFile($Path) } catch { return $false }
}

function Get-MediaKind {
    param([string]$Path)
    $ext = [System.IO.Path]::GetExtension($Path).ToLowerInvariant()
    if ($AudioExt -contains $ext) { return 'audio' }
    if ((Get-AlacProbeExt) -contains $ext -and (Test-AlacFile $Path)) { return 'audio' }
    return 'video'
}

function Get-AudioMediaFiles {
    foreach ($path in (Get-MediaFiles ($AudioExt + (Get-AlacProbeExt)))) {
        $ext = [System.IO.Path]::GetExtension($path).ToLowerInvariant()
        if ($AudioExt -contains $ext) { $path; continue }
        if (Test-AlacFile $path) { $path }
    }
}

function Resolve-MediaPath {
    param([string]$Text, [string[]]$Extensions)

    $Text = $Text.Trim().Trim('"').Trim("'")
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }

    $candidates = @($Text)
    try { $candidates += (Join-Path $MediaDir $Text) } catch { }
    foreach ($cand in $candidates) {
        try {
            if (Test-Path -LiteralPath $cand -PathType Leaf) { return (Resolve-Path -LiteralPath $cand).Path }
        }
        catch { }
    }

    
    $found = @(Get-MediaFiles $Extensions | Where-Object { Test-NameMatch $_ $Text })

    if ($found.Count -eq 0) { throw "No media found matching '$Text'." }
    if ($found.Count -eq 1) { return $found[0] }

    Write-Host ""
    Write-Host "  Looking for '$Text' - did you mean one of these?" -ForegroundColor Yellow
    Write-Host ""
    for ($i = 0; $i -lt $found.Count; $i++) {
        Write-Host "  $($i + 1). $([System.IO.Path]::GetFileName($found[$i]))"
    }
    Write-Host ""
    $choice = Read-Host "Enter number (or 0 to cancel)"
    $n = 0
    if (-not [int]::TryParse($choice, [ref]$n) -or $n -lt 1 -or $n -gt $found.Count) { return $null }
    return $found[$n - 1]
}

function Start-VideoMode {
    Write-Host ""
    $videoInput = Read-Host "Video (or audio) file path or name"
    if ([string]::IsNullOrWhiteSpace($videoInput)) { return }
    try {
        $resolved = Resolve-MediaPath $videoInput $AllExt
        if (-not $resolved) { Write-Host "  Cancelled." -ForegroundColor DarkGray; return }
        Start-VideoPlayback $resolved
    }
    catch { Write-Host "[VIDEO ERROR] $($_.Exception.Message)" -ForegroundColor Red }
}

# ---------------------------------------------------------------------------
# Audio mode
# ---------------------------------------------------------------------------
function Start-AudioMode {
$TrackArg = $global:AudioSearchArg

# Load tracks
$global:Tracks = @(Get-AudioMediaFiles)

if (-not $global:Tracks -and -not $global:AudioDirectFile) {
    Write-Host "No audio files found under $MediaDir" -ForegroundColor Yellow
    return
}

$global:CliTrackTarget = $null
if ($global:AudioDirectFile) { $global:CliTrackTarget = $global:AudioDirectFile }


if (-not [string]::IsNullOrWhiteSpace($TrackArg)) {
    $results = $global:Tracks | Where-Object {
        (Test-NameMatch $_ $TrackArg)
    }

    if (-not $results) {
        Write-Host "No tracks found matching '$TrackArg'." -ForegroundColor Red
        return
    }

    $list = @($results)

    if ($list.Count -eq 1) {
        $global:CliTrackTarget = $list[0]
    } else {
        Write-Host ""
        Write-Host "  Looking for '$TrackArg' - did you mean one of these?" -ForegroundColor Yellow
        Write-Host ""
        for ($i = 0; $i -lt $list.Count; $i++) {
            Write-Host "  $($i + 1). $([System.IO.Path]::GetFileName($list[$i]))"
        }
        Write-Host ""
        Write-Host "Enter number (or 0 to cancel): " -NoNewline -ForegroundColor Yellow
        $choice = Read-Host

        if ($choice -eq "0" -or $choice -eq "") {
            Write-Host "  Cancelled." -ForegroundColor DarkGray
            return
        }

        $choiceInt = 0
        if (-not [int]::TryParse($choice, [ref]$choiceInt) -or $choiceInt -lt 1 -or $choiceInt -gt $list.Count) {
            Write-Host "  Invalid selection." -ForegroundColor Red
            return
        }

        $global:CliTrackTarget = $list[$choiceInt - 1]
    }
}

$global:TempAudioDir  = Join-Path ([System.IO.Path]::GetTempPath()) ("play-ps1-" + $PID)
$global:TempAudioFile = $null

function Get-PlayablePath {
    param([string]$File)

    $ext = [System.IO.Path]::GetExtension($File).ToLowerInvariant()

    # Sanitize native FLAC metadata and validate the first frame before MFPlay.
    if ($ext -eq '.flac') {
        $flac = Join-Path $global:TempAudioDir ([guid]::NewGuid().ToString('N') + '.flac')
        try {
            [void][System.IO.Directory]::CreateDirectory($global:TempAudioDir)
            $err = [FlacMetadataSanitizer]::Prepare($File, $flac)
            if (-not $err) { $global:TempAudioFile = $flac; return $flac }
            Write-Host "  $err" -ForegroundColor Red
        }
        catch { Write-Host "  FLAC preparation failed: $($_.Exception.Message)" -ForegroundColor Red }
        if (Test-Path -LiteralPath $flac) { Remove-Item -LiteralPath $flac -Force -ErrorAction SilentlyContinue }
        return $File
    }

    # Ogg FLAC uses Ogg as its container; rebuild the native FLAC stream for MFPlay.
    if (($ext -eq '.ogg' -or $ext -eq '.oga' -or $ext -eq '.mp3') -and [OggFlacRemuxer]::IsOggFlac($File)) {
		$raw = Join-Path $global:TempAudioDir ([guid]::NewGuid().ToString('N') + '.raw.flac')
        $flac = Join-Path $global:TempAudioDir ([guid]::NewGuid().ToString('N') + '.flac')
        try {
            [void][System.IO.Directory]::CreateDirectory($global:TempAudioDir)
            $err = [OggFlacRemuxer]::Remux($File, $raw)
			if (-not $err) { $err = [FlacMetadataSanitizer]::Prepare($raw, $flac) }
            if (-not $err) { $global:TempAudioFile = $flac; return $flac }
            Write-Host "  $err" -ForegroundColor Red
        }
        catch { Write-Host "  Ogg FLAC preparation failed: $($_.Exception.Message)" -ForegroundColor Red }
		finally {
			if (Test-Path -LiteralPath $raw) {
				Remove-Item -LiteralPath $raw -Force -ErrorAction SilentlyContinue
			}
		}		
        if (Test-Path -LiteralPath $flac) { Remove-Item -LiteralPath $flac -Force -ErrorAction SilentlyContinue }
        return $File
    }

    # AAC stored in a CAF: Media Foundation cannot read the CAF container, so remux the packets to ADTS.
    if ($ext -eq '.caf' -and [DirectPcmAudioEngine]::IsCafAac($File)) {
        $adts = Join-Path $global:TempAudioDir ([guid]::NewGuid().ToString('N') + '.aac')
        try {
            [void][System.IO.Directory]::CreateDirectory($global:TempAudioDir)
            $err = [DirectPcmAudioEngine]::CafAacToAdts($File, $adts)
            if (-not $err) { $global:TempAudioFile = $adts; return $adts }
            Write-Host "  $err" -ForegroundColor Red
        }
        catch { }
        if (Test-Path -LiteralPath $adts) { Remove-Item -LiteralPath $adts -Force -ErrorAction SilentlyContinue }
        return $File
    }

    if ($ext -ne '.wav' -and $ext -ne '.mp3') { return $File }

    $prepared = Join-Path $global:TempAudioDir ([guid]::NewGuid().ToString('N') + $ext)
    try {
        [void][System.IO.Directory]::CreateDirectory($global:TempAudioDir)
        if ([WavFloatConverter]::TryPrepare($File, $prepared, ($ext -eq '.wav'))) {
            $global:TempAudioFile = $prepared
            return $prepared
        }
    }
    catch { }

    if (Test-Path -LiteralPath $prepared) {
        Remove-Item -LiteralPath $prepared -Force -ErrorAction SilentlyContinue
    }
    return $File
}

function Remove-TempAudio {
    if ($global:TempAudioFile -and (Test-Path -LiteralPath $global:TempAudioFile)) {
        Remove-Item -LiteralPath $global:TempAudioFile -Force -ErrorAction SilentlyContinue
    }
    $global:TempAudioFile = $null
}

function Shuffle-Queue {
    $currentFile = if ($global:PreSearchFile) {
        $global:PreSearchFile
    } elseif ($global:Queue -and $global:Queue.Count -gt 0) {
        $global:Queue[$global:Index]
    } else { $null }

    $global:PreSearchFile = $null

    $global:Queue       = @($global:Tracks | Sort-Object { Get-Random })
    $global:Index       = 0
    $global:CursorIndex = 0

    if ($currentFile) {
        $foundAt = [array]::IndexOf($global:Queue, $currentFile)
        $global:LastPlayedIndex = if ($foundAt -ge 0) { $foundAt } else { 0 }
    } else {
        $global:LastPlayedIndex = 0
    }
}

function Show-Queue {
    Write-Host "`n--- QUEUE ---"
    for ($i = 0; $i -lt $global:Queue.Count; $i++) {
        $name = [System.IO.Path]::GetFileName($global:Queue[$i])
        if ($i -eq $global:Index -and $i -eq $global:LastPlayedIndex) {
            Write-Host ">> * $name" -ForegroundColor Cyan
        } elseif ($i -eq $global:Index) {
            Write-Host ">>   $name" -ForegroundColor Green
        } elseif ($i -eq $global:LastPlayedIndex) {
            Write-Host "  *  $name" -ForegroundColor Yellow
        } else {
            Write-Host "     $name"
        }
    }
    $loopStatus   = if ($global:LoopMode)   { "ON" } else { "OFF" }
    $repeatStatus = if ($global:RepeatOne)  { "ON" } else { "OFF" }
    $searchStatus = if ($global:SearchMode) { " [SEARCH MODE]" } else { "" }
    Write-Host "   [Loop: $loopStatus]  [Repeat: $repeatStatus]  [Vol: $global:Volume%]$searchStatus" -ForegroundColor DarkCyan
    Write-Host "--------------"
    Write-Host "  Q = View Queue/Navigate" -ForegroundColor DarkGray
}

function Open-Navigator {
    $global:CursorIndex = $global:Index

    while ($true) {
        [console]::Clear()
        Write-Host "`n--- NAVIGATOR ---"
        for ($i = 0; $i -lt $global:Queue.Count; $i++) {
            $name = [System.IO.Path]::GetFileName($global:Queue[$i])
            if ($i -eq $global:Index -and $i -eq $global:CursorIndex) {
                Write-Host ">> * $name" -ForegroundColor Cyan
            } elseif ($i -eq $global:Index) {
                Write-Host ">>   $name" -ForegroundColor Green
            } elseif ($i -eq $global:CursorIndex) {
                Write-Host "  *  $name" -ForegroundColor Yellow
            } else {
                Write-Host "     $name"
            }
        }
        $loopStatus   = if ($global:LoopMode)   { "ON" } else { "OFF" }
        $repeatStatus = if ($global:RepeatOne)  { "ON" } else { "OFF" }
        $searchStatus = if ($global:SearchMode) { " [SEARCH MODE]" } else { "" }
        Write-Host "   [Loop: $loopStatus]  [Repeat: $repeatStatus]  [Vol: $global:Volume%]$searchStatus" -ForegroundColor DarkCyan
        Write-Host "--------------"
        Write-Host "  Up/Down = Navigate | Enter = Play | F = Search | P = Pause | Q = Close" -ForegroundColor DarkGray
        Write-Host ""

        while (-not [console]::KeyAvailable) {
            [System.Windows.Forms.Application]::DoEvents()
            Start-Sleep -Milliseconds 30
        }
        $k = [console]::ReadKey($true).Key
        switch ($k) {
            "UpArrow" {
                if ($global:CursorIndex -gt 0) {
                    $global:CursorIndex--
                } else {
                    $global:CursorIndex = $global:Queue.Count - 1
                }
            }
            "DownArrow" {
                if ($global:CursorIndex -lt ($global:Queue.Count - 1)) {
                    $global:CursorIndex++
                } else {
                    $global:CursorIndex = 0
                }
            }
            "Enter" {
                $global:LastPlayedIndex = $global:Index
                Stop-Current
                $global:Index = $global:CursorIndex
                [console]::Clear()
                Play-Current
                return
            }
            "P" { Toggle-Pause }
            "F" {
                [console]::Clear()
                Write-Host "Search: " -NoNewline -ForegroundColor Yellow
                $query = Read-Host

                if (-not $query) { break }

                $results = $global:Tracks | Where-Object {
                    (Test-NameMatch $_ $query)
                }

                if (-not $results) {
                    Write-Host "  No match found for '$query'." -ForegroundColor Red
                    Start-Sleep -Milliseconds 800
                    break
                }

                $list = @($results)
                Write-Host ""
                for ($i = 0; $i -lt $list.Count; $i++) {
                    Write-Host "  $($i + 1). $([System.IO.Path]::GetFileName($list[$i]))"
                }
                Write-Host ""
                Write-Host "Enter number (append 'a' to add to queue only, 0 to cancel): " -NoNewline -ForegroundColor Yellow
                $choice = Read-Host

                if ($choice -eq "0" -or $choice -eq "") { break }

                $addOnly = $false
                if ($choice.Length -ge 2 -and $choice.ToUpper().EndsWith('A')) {
                    $addOnly = $true
                    $choice = $choice.Substring(0, $choice.Length - 1)
                }

                $choiceInt = 0
                if (-not [int]::TryParse($choice, [ref]$choiceInt) -or $choiceInt -lt 1 -or $choiceInt -gt $list.Count) {
                    Write-Host "  Invalid selection." -ForegroundColor Red
                    Start-Sleep -Milliseconds 800
                    break
                }

                $chosen = $list[$choiceInt - 1]

                if ($addOnly) {
                    if ($global:Queue -contains $chosen) {
                        Write-Host "  Track already in queue." -ForegroundColor Yellow
                        Start-Sleep -Milliseconds 800
                        break
                    }
                    $global:Queue = $global:Queue + $chosen
                    Write-Host "  Added to queue." -ForegroundColor Green
                    Start-Sleep -Milliseconds 800
                    break
                }

                $newIndex = [array]::IndexOf($global:Queue, $chosen)
                if ($newIndex -lt 0) {
                    $global:Queue = $global:Queue + $chosen
                    $newIndex     = $global:Queue.Count - 1
                }

                $global:LastPlayedIndex = $global:Index
                Stop-Current
                $global:Index       = $newIndex
                $global:CursorIndex = $newIndex
                [console]::Clear()
                Play-Current
                return
            }
            "Q" {
                [console]::Clear()
                Write-Host "Now playing: $(Split-Path $global:Queue[$global:Index] -Leaf)" -ForegroundColor Cyan
                Write-Host ""
                Write-Host "Controls:"
                Write-Host "  N = Next       | B = Previous  | P = Pause/Play"
                Write-Host "  S = Shuffle    | Q = View Queue | QQ = Navigate | F = Search"
                Write-Host "  L = Toggle Loop (queue) | R = Toggle Repeat (current track)"
                Write-Host "  < / > = Seek -/+ 5s | + = Volume Up  | - = Volume Down"
                Write-Host "  X = Exit"
                Write-Host ""
                return
            }
        }
    }
}

function Get-TrackDuration {
    if ($global:Alias -eq 'DirectPCM') { return [long][DirectPcmAudioEngine]::GetDurationMilliseconds() }
    return [long][NativeMfAudioEngine]::GetDurationMilliseconds()
}

function Get-TrackPosition {
    if ($global:Alias -eq 'DirectPCM') { return [long][DirectPcmAudioEngine]::GetPositionMilliseconds() }
    return [long][NativeMfAudioEngine]::GetPositionMilliseconds()
}

function Format-Time($ms) {
    $totalSec = [math]::Floor($ms / 1000)
    $min = [math]::Floor($totalSec / 60)
    $sec = $totalSec % 60
    return "{0}:{1:00}" -f $min, $sec
}

function Show-Progress {
    if (-not $global:Alias) { return }
    $pos = Get-TrackPosition
    $dur = Get-TrackDuration
	if ($dur -gt 0) { $global:ProgressLastDuration = [long]$dur }
	elseif ($global:ProgressLastDuration -gt 0) { $dur = [long]$global:ProgressLastDuration }
    if ($dur -le 0) { return }
	if ($pos -gt 0 -and $pos -le $dur) {
		$global:ProgressLastPosition = [long]$pos
	} elseif ($global:ProgressLastPosition -gt 0) {
		$pos = [long]$global:ProgressLastPosition
	}
	if ($global:Alias -ne 'DirectPCM' -and $global:AudioHasPlayed) {
		try {
			if ([NativeMfAudioEngine]::GetState() -eq 1) { $pos = $dur }
		} catch { }
	}
	$pos = [long][math]::Max(0, [math]::Min($dur, $pos))
    $posStr = Format-Time $pos
    $durStr = Format-Time $dur
    $pct = [int][math]::Max(0, [math]::Min(30, [math]::Floor(($pos / $dur) * 30)))
    $bar = ("[" + "#" * $pct + "-" * (30 - $pct) + "]")
    $state = if ($global:Paused) { "PAUSED" } else { "PLAYING" }
    Write-Host "`r  $state  $bar  $posStr / $durStr   " -NoNewline
}

function Set-PlayerVolume($vol, $quiet = $false) {
    $global:Volume = [math]::Max(0, [math]::Min(100, $vol))
    if ($global:Alias -eq 'DirectPCM') { [void][DirectPcmAudioEngine]::SetVolume($global:Volume) }
    else { [void][NativeMfAudioEngine]::SetVolume($global:Volume) }
    if (-not $quiet) { Write-Host "`r  Volume: $global:Volume%   " -NoNewline }
}

function Play-Current {
    Stop-Current
	$global:ProgressLastDuration = 0L
	$global:ProgressLastPosition = 0L
    $file = $global:Queue[$global:Index]
    Write-Host "`nNow playing: $(Split-Path $file -Leaf)" -ForegroundColor Cyan
    Show-Notification "Now Playing" (Split-Path $file -Leaf)

    $ext = [System.IO.Path]::GetExtension($file).ToLowerInvariant()
    if ($ext -eq '.wav') {
        try {
            if ([DirectPcmAudioEngine]::OpenWavFloat($file)) {
                $global:Alias = 'DirectPCM'
                $global:Paused = $false
                $global:AudioHasPlayed = $true
                $global:PlayStartedAt = [DateTime]::UtcNow
                $global:ArrowSteps = 0
                Update-KeyBuffer
                $global:SeekEnabled = $true
                Set-PlayerVolume $global:Volume $true
                return
            }
        }
        catch {
            [DirectPcmAudioEngine]::Close()
            # Fall through to the existing PCM-temp-WAV/MFPlay path if direct
            # waveOut playback cannot be opened for this float WAV.
        }
    }

    if (($ext -eq '.ogg' -or $ext -eq '.oga') -and [DirectPcmAudioEngine]::IsOggPcm($file)) {
        try {
            [DirectPcmAudioEngine]::OpenOggPcm($file)
            $global:Alias = 'DirectPCM'
            $global:Paused = $false
            $global:AudioHasPlayed = $true
            $global:PlayStartedAt = [DateTime]::UtcNow
            $global:ArrowSteps = 0
            Update-KeyBuffer
            $global:SeekEnabled = $true
            Set-PlayerVolume $global:Volume $true
        }
        catch {
            [DirectPcmAudioEngine]::Close()
            Write-Host "  Could not decode OggPCM: $($_.Exception.Message)" -ForegroundColor Red
        }
        return
    }
	
	if ($ext -eq '.mp3' -and [OggFlacRemuxer]::IsOggFlac($file)) {
        $flacPath = Get-PlayablePath $file
        if ($flacPath -eq $file) {
            Write-Host "  Could not prepare Ogg FLAC for playback." -ForegroundColor Red
            return
        }
        try {
            [NativeMfAudioEngine]::Open($flacPath)
            $global:Alias = 'MFPlayAudio'
            [System.Windows.Forms.Application]::DoEvents()
            Set-PlayerVolume $global:Volume $true
            $global:Paused = $false
            $global:AudioHasPlayed = $false
            $global:PlayStartedAt = [DateTime]::UtcNow
            $global:ArrowSteps = 0
            Update-KeyBuffer
            $global:SeekEnabled = $true
        }
        catch {
            Remove-TempAudio
            [NativeMfAudioEngine]::Close()
            $global:Alias = $null
            Write-Host "  Could not decode/play Ogg FLAC: $($_.Exception.Message)" -ForegroundColor Red
        }
        return
    }

    if ($ext -eq '.ogg' -or $ext -eq '.oga' -or $ext -eq '.aiff' -or $ext -eq '.aif' -or $ext -eq '.aifc') {
        # Ogg FLAC must be handled before the generic Ogg Vorbis/Opus path.
        # The previous routing sent it to the Vorbis decoder and then tried the
        # original Ogg file in MFPlay, bypassing the reconstructed FLAC stream.
        if (($ext -eq '.ogg' -or $ext -eq '.oga') -and [OggFlacRemuxer]::IsOggFlac($file)) {
            $flacPath = Get-PlayablePath $file
            if ($flacPath -eq $file) {
                Write-Host "  Could not prepare Ogg FLAC for playback." -ForegroundColor Red
                return
            }
            try {
                [NativeMfAudioEngine]::Open($flacPath)
                $global:Alias = 'MFPlayAudio'
                [System.Windows.Forms.Application]::DoEvents()
                Set-PlayerVolume $global:Volume $true
                $global:Paused = $false
                $global:AudioHasPlayed = $false
                $global:PlayStartedAt = [DateTime]::UtcNow
                $global:ArrowSteps = 0
                Update-KeyBuffer
                $global:SeekEnabled = $true
            }
            catch {
                Remove-TempAudio
                [NativeMfAudioEngine]::Close()
                $global:Alias = $null
                Write-Host "  Could not decode/play Ogg FLAC: $($_.Exception.Message)" -ForegroundColor Red
            }
            return
        }
        try {
            if (($ext -eq '.ogg' -or $ext -eq '.oga') -and [DirectPcmAudioEngine]::IsOggOpus($file)) {
                # Opus stored in an .ogg container
                [DirectPcmAudioEngine]::OpenOpus($file)
            } elseif ($ext -eq '.ogg' -or $ext -eq '.oga') {
                #Write-Host "  Decoding OGG Vorbis directly to memory..." -ForegroundColor DarkCyan
                [DirectPcmAudioEngine]::Open($file)
            } else {
                #Write-Host "  Decoding AIFF directly to memory..." -ForegroundColor DarkCyan
                [DirectPcmAudioEngine]::OpenAiff($file)
            }
            $global:Alias = 'DirectPCM'
            $global:Paused = $false
            $global:AudioHasPlayed = $true
            $global:PlayStartedAt = [DateTime]::UtcNow
            $global:ArrowSteps = 0
            Update-KeyBuffer
            $global:SeekEnabled = $true
            Set-PlayerVolume $global:Volume $true
        }
        catch {
            [DirectPcmAudioEngine]::Close()

            try {
                [NativeMfAudioEngine]::Open($file)
                $global:Alias = 'MFPlayAudio'
                $global:Paused = $false
                $global:AudioHasPlayed = $false
                $global:PlayStartedAt = [DateTime]::UtcNow
                $global:ArrowSteps = 0
                Update-KeyBuffer
                $global:SeekEnabled = $true
                Set-PlayerVolume $global:Volume $true
            }
            catch {
                $global:Alias = $null
                Write-Host "  Could not decode/play $ext`: $($_.Exception.Message)" -ForegroundColor Red
                if ($ext -eq '.ogg' -or $ext -eq '.oga') { Show-CodecHint 'a supported Ogg audio stream' }
            }
        }
        return
    }

    if ($ext -eq '.opus') {
        try {
            [DirectPcmAudioEngine]::OpenOpus($file)
            $global:Alias = 'DirectPCM'
            $global:Paused = $false
            $global:AudioHasPlayed = $true
            $global:PlayStartedAt = [DateTime]::UtcNow
            $global:ArrowSteps = 0
            Update-KeyBuffer
            $global:SeekEnabled = $true
            Set-PlayerVolume $global:Volume $true
            return
        }
        catch {
            [DirectPcmAudioEngine]::Close()
            $global:Alias = $null
            Write-Host "  Could not decode/play Opus: $($_.Exception.Message)" -ForegroundColor Red
            Show-CodecHint '.opus'
            return
        }
    }

    if ($ext -eq '.caf' -and -not (Test-AlacFile $file) -and -not [DirectPcmAudioEngine]::IsCafAac($file)) {
        try {
            [DirectPcmAudioEngine]::OpenCafPcm($file)
            $global:Alias = 'DirectPCM'
            $global:Paused = $false
            $global:AudioHasPlayed = $true
            $global:PlayStartedAt = [DateTime]::UtcNow
            $global:ArrowSteps = 0
            Update-KeyBuffer
            $global:SeekEnabled = $true
            Set-PlayerVolume $global:Volume $true
            return
        }
        catch {
            [DirectPcmAudioEngine]::Close()
            $global:Alias = $null
            Write-Host "  Could not decode/play CAF: $($_.Exception.Message)" -ForegroundColor Red
            return
        }
    }

    $useAlac = ($ext -eq '.m4a' -or $ext -eq '.alac' -or $ext -eq '.m4b')
    if ((Get-AlacProbeExt) -contains $ext) { $useAlac = Test-AlacFile $file }
    if ($useAlac) {
        try {
            if ([DirectPcmAudioEngine]::OpenAlac($file)) {
                $global:Alias = 'DirectPCM'
                $global:Paused = $false
                $global:AudioHasPlayed = $true
                $global:PlayStartedAt = [DateTime]::UtcNow
                $global:ArrowSteps = 0
                Update-KeyBuffer
                $global:SeekEnabled = $true
                Set-PlayerVolume $global:Volume $true
                return
            }
        }
        catch { [DirectPcmAudioEngine]::Close() }   # fall through to MFPlay
    }

    $playPath = Get-PlayablePath $file
    try {
        [NativeMfAudioEngine]::Open($playPath)
    }
    catch {
        $opened = $false
        if ($playPath -ne $file) {
            Remove-TempAudio
            try { [NativeMfAudioEngine]::Open($file); $opened = $true } catch { }
        }
        if (-not $opened) {
            Write-Host "  Could not open audio: $($_.Exception.Message)" -ForegroundColor Red
            $global:Alias = $null
            return
        }
    }

    $global:Alias = 'MFPlayAudio'
    [System.Windows.Forms.Application]::DoEvents()
    # Open() starts playback itself once MFPlay finishes its asynchronous load.
    Set-PlayerVolume $global:Volume $true

    $global:Paused = $false
    $global:AudioHasPlayed = $false
    $global:PlayStartedAt = [DateTime]::UtcNow
    $global:ArrowSteps = 0
    Update-KeyBuffer
    $global:SeekEnabled = $true
}

function Stop-Current {
    $global:SeekEnabled = $false
    if ($global:Alias -eq 'DirectPCM') {
        [DirectPcmAudioEngine]::Stop(); [DirectPcmAudioEngine]::Close(); $global:Alias = $null
    } elseif ($global:Alias) {
        try { [NativeMfAudioEngine]::Stop() } catch { }
        [NativeMfAudioEngine]::Close()
        $global:Alias = $null
    }
    Remove-TempAudio
}

function Toggle-Pause {
    if (-not $global:Alias) { return }
    try {
        if ($global:Alias -eq 'DirectPCM') {
            if ($global:Paused) { [DirectPcmAudioEngine]::Play(); $global:Paused = $false }
            else { [DirectPcmAudioEngine]::Pause(); $global:Paused = $true }
            return
        }
        if ($global:Paused) {
            [NativeMfAudioEngine]::Play()
            $global:Paused = $false
        }
        else {
            [NativeMfAudioEngine]::Pause()
            $global:Paused = $true
        }
    }
    catch { Write-Host "`n  Playback control error: $($_.Exception.Message)" -ForegroundColor Red }
}

# ---------------------------------------------------------------------------
# Key sorting and seeking
# ---------------------------------------------------------------------------

function Update-KeyBuffer {
    while ([console]::KeyAvailable) {
        $k = [console]::ReadKey($true).Key
        if ($k -eq "LeftArrow")       { if ($global:SeekEnabled) { $global:ArrowSteps-- } }
        elseif ($k -eq "RightArrow")  { if ($global:SeekEnabled) { $global:ArrowSteps++ } }
        elseif ($global:ValidKeys -contains $k) { $global:LetterQueue.Enqueue([string]$k) }
    }
}

function Get-PriorityKey {
    Update-KeyBuffer

    if ($global:LetterQueue.Count -gt 0) {
        $global:ArrowSteps = 0
        return $global:LetterQueue.Dequeue()
    }

    if ($global:SeekEnabled -and $global:ArrowSteps -ne 0) {
        $steps = [math]::Max(-3, [math]::Min(3, $global:ArrowSteps))
        $global:ArrowSteps    = 0
        $global:PendingSeekMs = $steps * 5000
        return "Seek"
    }

    $global:ArrowSteps = 0
    return $null
}

function Seek-Relative {
    param([int]$DeltaMs)
    if (-not $global:Alias -or -not $global:SeekEnabled) { return }
    $duration = Get-TrackDuration
    if ($duration -le 0) { return }
    $position = Get-TrackPosition
    $target = [long][math]::Max(0, [math]::Min($duration, $position + $DeltaMs))
    try {
        if ($global:Alias -eq 'DirectPCM') { [DirectPcmAudioEngine]::SetPositionMilliseconds($target) }
        else { [NativeMfAudioEngine]::SetPositionMilliseconds($target) }
        Show-Progress
    }
    catch { Write-Host "`n  Seek error: $($_.Exception.Message)" -ForegroundColor Red }
}

function Toggle-Loop {
    $global:LoopMode = -not $global:LoopMode
    $status = if ($global:LoopMode) { "ON" } else { "OFF" }
    Write-Host "`n  Loop mode: $status" -ForegroundColor DarkCyan
}

function Toggle-Repeat {
    $global:RepeatOne = -not $global:RepeatOne
    $status = if ($global:RepeatOne) { "ON" } else { "OFF" }
    Write-Host "`n  Repeat current track: $status" -ForegroundColor DarkCyan
}

function Next-Track {
    $global:LastPlayedIndex = $global:Index
    Stop-Current
    $global:Index++
    if ($global:Index -ge $global:Queue.Count) { $global:Index = 0 }
    Play-Current
}

function Prev-Track {
    $global:LastPlayedIndex = $global:Index
    Stop-Current
    $global:Index--
    if ($global:Index -lt 0) { $global:Index = $global:Queue.Count - 1 }
    Play-Current
}

function Resume-IfWasPlaying($wasPlaying) {
    if ($wasPlaying) {
        try {
            if ($global:Alias -eq 'DirectPCM') { [DirectPcmAudioEngine]::Play() }
            else { [NativeMfAudioEngine]::Play() }
        } catch { }
        $global:Paused = $false
    }
}

function Search-And-Play {
    Write-Host ""
    $wasPlaying = (-not $global:Paused) -and $global:Alias
    if ($wasPlaying) {
        try {
            if ($global:Alias -eq 'DirectPCM') { [DirectPcmAudioEngine]::Pause() }
            else { [NativeMfAudioEngine]::Pause() }
        } catch { }
        $global:Paused = $true
    }

    Write-Host "Search: " -NoNewline -ForegroundColor Yellow
    $query = Read-Host

    if (-not $query) {
        Resume-IfWasPlaying $wasPlaying
        Write-Host "  Search cancelled." -ForegroundColor DarkGray
        return
    }

    $results = $global:Tracks | Where-Object {
        (Test-NameMatch $_ $query)
    }

    if (-not $results) {
        Resume-IfWasPlaying $wasPlaying
        Write-Host "  No matches found for '$query'." -ForegroundColor Red
        return
    }

    $list = @($results)
    Write-Host ""
    for ($i = 0; $i -lt $list.Count; $i++) {
        Write-Host "  $($i + 1). $([System.IO.Path]::GetFileName($list[$i]))"
    }
    Write-Host ""
    Write-Host "Enter number (append 'a' to add to queue only, 0 to cancel): " -NoNewline -ForegroundColor Yellow
    $choice = (Read-Host).Trim()

    if ($choice -eq "0" -or $choice -eq "") {
        Resume-IfWasPlaying $wasPlaying
        Write-Host "  Cancelled." -ForegroundColor DarkGray
        return
    }

    # A suffix allows queue-only additions without interrupting the current track.
    $addOnly = $choice.EndsWith('a', [System.StringComparison]::OrdinalIgnoreCase)
    if ($addOnly) { $choice = $choice.Substring(0, $choice.Length - 1).Trim() }

    $choiceInt = 0
    if (-not [int]::TryParse($choice, [ref]$choiceInt) -or $choiceInt -lt 1 -or $choiceInt -gt $list.Count) {
        Resume-IfWasPlaying $wasPlaying
        Write-Host "  Invalid selection. Use a number or a number followed by 'a'." -ForegroundColor Red
        return
    }

    $chosen = $list[$choiceInt - 1]

    if ($addOnly) {
        if ($global:Queue -contains $chosen) {
            Write-Host "  Track already in queue." -ForegroundColor Yellow
        } else {
            # Append without replacing the queue or changing the current track.
            $global:Queue = @($global:Queue) + @($chosen)
            Write-Host "  Added to queue: $(Split-Path -Leaf $chosen)" -ForegroundColor Green
        }
        Resume-IfWasPlaying $wasPlaying
        return
    }

    $global:LastPlayedIndex = $global:Index
    Stop-Current

    if (-not $global:SearchMode) {
        $global:PreSearchQueue = $global:Queue
        $global:PreSearchIndex = $global:Index
    }
    $global:PreSearchFile = $chosen
    $global:SearchMode    = $true

    $global:Queue     = @($chosen)
    $global:Index     = 0
    $global:LoopMode  = $false
    $global:RepeatOne = $false

    Write-Host "  [Search mode: playing single track]" -ForegroundColor DarkYellow
    Play-Current
}

function Exit-SearchMode {
    $global:PreSearchFile   = $global:Queue[$global:Index]
    $global:Queue           = @($global:PreSearchQueue)
    $global:Index           = $global:PreSearchIndex
    $global:LoopMode        = $false
    $global:RepeatOne       = $false
    $global:SearchMode      = $false
}

function Start-EndOfQueueCountdown {
    $global:WaitingForLoop = $true

    if ($global:Queue.Count -eq 1) {
        $trackName = [System.IO.Path]::GetFileName($global:Queue[0])
        Write-Host "`nFinished: $trackName" -ForegroundColor DarkYellow
        Write-Host "Press L to replay this track, or exiting in..." -ForegroundColor Yellow
        Show-Notification "Track Finished" "Press L to replay, or player exits in 5 seconds."
    } else {
        Write-Host "`nQueue finished. Press L to loop, or exiting in..." -ForegroundColor Yellow
        Show-Notification "Queue Finished" "Press L to loop, or player exits in 5 seconds."
    }

    for ($i = 5; $i -ge 1; $i--) {
        Write-Host "$i..." -ForegroundColor Yellow -NoNewline
        for ($t = 0; $t -lt 4; $t++) {
            if ([console]::KeyAvailable) {
                $k = [console]::ReadKey($true).Key
                if ($k -eq "L") {
                    Write-Host ""
                    $global:LastPlayedIndex = $global:Index
                    $global:Index           = 0
                    $global:WaitingForLoop  = $false
                    if ($global:Queue.Count -eq 1) {
                        Write-Host "  Replaying track..." -ForegroundColor Green
                    } else {
                        Write-Host "  Looping queue from start!" -ForegroundColor Green
                    }
                    Play-Current
                    return
                }
                if ($k -eq "X") {
                    Write-Host ""
                    Stop-Current
                    $global:Running        = $false
                    $global:WaitingForLoop = $false
                    if ($global:SearchMode) { Exit-SearchMode }
                    return
                }
            }
            [System.Windows.Forms.Application]::DoEvents()
            Start-Sleep -Milliseconds 250
        }
    }

    Write-Host ""
    Write-Host "Exiting." -ForegroundColor Red
    Stop-Current
    if ($global:SearchMode) { Exit-SearchMode }
    $global:Running        = $false
    $global:WaitingForLoop = $false
}

# Initialize
$global:Alias           = $null
$global:LoopMode        = $false
$global:RepeatOne       = $false
$global:Paused          = $false
$global:Running         = $true
$global:WaitingForLoop  = $false
$global:Volume          = 100
$global:SearchMode      = $false
$global:PreSearchQueue  = $null
$global:PreSearchIndex  = 0
$global:CursorIndex     = 0
$global:LastPlayedIndex = 0
$global:QueueOpen       = $false
#$global:PreSearchFile   = $null
$global:AudioHasPlayed  = $false
$global:ProgressLastDuration = 0L
$global:ProgressLastPosition = 0L
$global:PlayStartedAt   = [DateTime]::UtcNow
$global:ValidKeys = @('N','B','P','S','Q','L','R','F','OemPlus','OemMinus','X')

# Seek state
$global:SeekEnabled   = $false
$global:ArrowSteps    = 0
$global:PendingSeekMs = 0
$global:LetterQueue   = New-Object System.Collections.Queue

[void][NativeMfAudioEngine]::SetVolume($global:Volume)
Shuffle-Queue

if ($global:CliTrackTarget) {
    $global:PreSearchQueue = @($global:Queue)
    $global:PreSearchIndex = 0
    $global:SearchMode     = $true
    $global:Queue          = @($global:CliTrackTarget)
    $global:Index          = 0
    $global:LoopMode       = $false
    $global:RepeatOne      = $false
    Write-Host "  [Search mode: playing single track]" -ForegroundColor DarkYellow
}

Show-Queue
Play-Current

Write-Host "Controls:"
Write-Host "  N = Next       | B = Previous  | P = Pause/Play"
Write-Host "  S = Shuffle    | Q = View Queue | QQ = Navigate | F = Search"
Write-Host "  L = Toggle Loop (queue) | R = Toggle Repeat (current track)"
Write-Host "  < / > = Seek -/+ 5s | + = Volume Up  | - = Volume Down"
Write-Host "  X = Exit"
Write-Host "  (Loop and Repeat are OFF by default.)"
Write-Host ""

# Main loop (try/finally so the temp audio copy is removed even on Ctrl+C)
try {
while ($global:Running) {

    if (-not $global:WaitingForLoop) { Show-Progress }

    $key = if (-not $global:WaitingForLoop) { Get-PriorityKey } else { $null }
    if ($key) {

        if ($global:QueueOpen) {
            switch ($key) {
                "Q" {
                    $global:QueueOpen = $false
                    Open-Navigator
                }
                default {
                    $global:QueueOpen = $false
                    Write-Host ""
                    switch ($key) {
                        "N"        { Next-Track }
                        "B"        { Prev-Track }
                        "P"        { Toggle-Pause }
                        "S"        {
                            if ($global:SearchMode) { Exit-SearchMode }
                            Write-Host "`n  Shuffling..." -ForegroundColor Yellow
                            Stop-Current
                            Shuffle-Queue
                            Show-Queue
                            Play-Current
                        }
                        "L"        { Toggle-Loop }
                        "R"        { Toggle-Repeat }
                        "F"        { Search-And-Play }
                        "OemPlus"  { Set-PlayerVolume ($global:Volume + 10) }
                        "OemMinus" { Set-PlayerVolume ($global:Volume - 10) }
                        "X"        {
                            Write-Host ""
                            Stop-Current
                            $global:Running = $false
                        }
                        "Seek"      { Seek-Relative $global:PendingSeekMs }
                        "UpArrow"   { }
                        "DownArrow" { }
                    }
                }
            }

        } else {
            switch ($key) {
                "N"        { Write-Host ""; Next-Track }
                "B"        { Write-Host ""; Prev-Track }
                "P"        { Toggle-Pause }
                "S"        {
                    if ($global:SearchMode) { Exit-SearchMode }
                    Write-Host "`n  Shuffling..." -ForegroundColor Yellow
                    Stop-Current
                    Shuffle-Queue
                    Show-Queue
                    Play-Current
                }
                "Q"        {
                    $global:QueueOpen   = $true
                    $global:CursorIndex = $global:Index
                    Write-Host ""
                    Show-Queue
                }
                "L"        { Toggle-Loop }
                "R"        { Toggle-Repeat }
                "F"        { Search-And-Play }
                "OemPlus"  { Set-PlayerVolume ($global:Volume + 10) }
                "OemMinus" { Set-PlayerVolume ($global:Volume - 10) }
                "X"        {
                    Write-Host ""
                    Stop-Current
                    $global:Running = $false
                }
                "Seek"      { Seek-Relative $global:PendingSeekMs }
                "UpArrow"   { }
                "DownArrow" { }
            }
        }
    }

    # Auto-next when track ends
    if (-not $global:WaitingForLoop -and $global:Alias) {
        $mediaState = 0
        try {
            if ($global:Alias -eq 'DirectPCM') { $mediaState = [DirectPcmAudioEngine]::GetState() }
            else { $mediaState = [NativeMfAudioEngine]::GetState() }
        } catch { }

        if ($mediaState -eq 2 -and -not $global:AudioHasPlayed) {
            $global:AudioHasPlayed = $true
            # Re-apply volume now that the media item is fully loaded.
            Set-PlayerVolume $global:Volume $true
        }

        $loadFailed = $false
        if (-not $global:AudioHasPlayed -and -not $global:Paused -and $mediaState -ne 2 -and
            ([DateTime]::UtcNow - $global:PlayStartedAt).TotalSeconds -gt 8) {
            $loadFailed = $true
            $failedFile = $global:Queue[$global:Index]
            Write-Host "`n  Could not play '$(Split-Path $failedFile -Leaf)'. Skipping." -ForegroundColor Red
            Show-CodecHint ([System.IO.Path]::GetExtension($failedFile).ToLowerInvariant())
        }

        if ($loadFailed -or ($mediaState -eq 1 -and $global:AudioHasPlayed -and -not $global:Paused)) {
            $global:SeekEnabled = $false

            if ($global:RepeatOne -and -not $loadFailed) {
                $global:LastPlayedIndex = $global:Index
                Stop-Current
                Play-Current
            } elseif ($global:Index + 1 -ge $global:Queue.Count) {
                if ($global:LoopMode) {
                    $global:LastPlayedIndex = $global:Index
                    Write-Host "`n  Restarting queue..." -ForegroundColor DarkCyan
                    $global:Index = 0
                    Play-Current
                } else {
                    Start-EndOfQueueCountdown
                }
            } else {
                $global:LastPlayedIndex = $global:Index
                $global:Index++
                Play-Current
            }
        }
    }

    # MFPlay completes its asynchronous media load through window messages on this
    # thread. Without a message pump the file never opens and nothing plays.
    for ($pump = 0; $pump -lt 4; $pump++) {
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 50
    }
}
}
finally {
    Stop-Current
    Remove-NotifyIcon
    if (Test-Path -LiteralPath $global:TempAudioDir) {
        Remove-Item -LiteralPath $global:TempAudioDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
}

# ---------------------------------------------------------------------------
# Main menu
# ---------------------------------------------------------------------------
function Invoke-DirectPlay {
    param([string]$Text)
    try {
        $path = Resolve-MediaPath $Text $AllExt
        if (-not $path) { Write-Host "  Cancelled." -ForegroundColor DarkGray; return }

        if ((Get-MediaKind $path) -eq 'audio') {
            $global:AudioSearchArg  = $null
            $global:AudioDirectFile = $path
            Start-AudioMode
        }
        else {
            Start-VideoPlayback $path
        }
    }
    catch { Write-Host "[ERROR] $($_.Exception.Message)" -ForegroundColor Red }
}

if (-not [string]::IsNullOrWhiteSpace($Name)) {
    Invoke-DirectPlay $Name
    Remove-NotifyIcon
    exit
}

try {
    while ($true) {
        Clear-Host
        Write-Host "====================================" -ForegroundColor DarkCyan
        Write-Host "   WINDOWS PS1 MEDIA PLAYER CLI" -ForegroundColor Cyan
        Write-Host "====================================" -ForegroundColor DarkCyan
        Write-Host "  1. Audio  (MP3 / WAV / FLAC / M4A / M4B / AAC / WMA / OGG / OGA / OGG PCM / OPUS / AIFF / AIF / AIFC / ALAC / CAF)"
        Write-Host "  2. Video  (GUI window; also opens any audio file)"
        Write-Host "  0. Exit"
        Write-Host ""
        $choice = Read-Host "Select a mode"
        switch ($choice) {
            '1' {
                $global:AudioSearchArg = Read-Host "Optional track-name search (Enter for full library)"
                if ([string]::IsNullOrWhiteSpace($global:AudioSearchArg)) { $global:AudioSearchArg = $null }
                Start-AudioMode
                $global:AudioSearchArg = $null
                Read-Host "Press Enter to return to the main menu" | Out-Null
            }
            '2' {
                Start-VideoMode
                Read-Host "Press Enter to return to the main menu" | Out-Null
            }
            '0' { break }
            default { Write-Host "Invalid selection." -ForegroundColor Red; Start-Sleep -Milliseconds 700 }
        }
        if ($choice -eq '0') { break }
    }
}
finally {
    Remove-NotifyIcon
}
