using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Microsoft.Win32;

namespace AntigravityToastReply
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct NOTIFICATION_USER_INPUT_DATA
    {
        [MarshalAs(UnmanagedType.LPWStr)]
        public string Key;
        [MarshalAs(UnmanagedType.LPWStr)]
        public string Value;
    }

    [ComImport]
    [Guid("53E31837-6600-4A81-9395-75CFFE746F94")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface INotificationActivationCallback
    {
        void Activate(
            [In, MarshalAs(UnmanagedType.LPWStr)] string appUserModelId,
            [In, MarshalAs(UnmanagedType.LPWStr)] string invokedArgs,
            [In, MarshalAs(UnmanagedType.LPArray, SizeParamIndex = 3)] NOTIFICATION_USER_INPUT_DATA[] data,
            [In, MarshalAs(UnmanagedType.U4)] uint dataCount);
    }

    [ComImport]
    [Guid("00000001-0000-0000-C000-000000000046")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IClassFactory
    {
        [PreserveSig]
        int CreateInstance(IntPtr pUnkOuter, ref Guid riid, out IntPtr ppvObject);

        [PreserveSig]
        int LockServer([MarshalAs(UnmanagedType.Bool)] bool fLock);
    }

    [ComVisible(true)]
    public class ToastNotificationActivator : INotificationActivationCallback
    {
        public void Activate(
            string appUserModelId,
            string invokedArgs,
            NOTIFICATION_USER_INPUT_DATA[] data,
            uint dataCount)
        {
            try
            {
                var inputMap = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                if (data != null)
                {
                    for (int i = 0; i < data.Length && i < dataCount; i++)
                    {
                        if (!string.IsNullOrEmpty(data[i].Key))
                        {
                            inputMap[data[i].Key] = data[i].Value ?? string.Empty;
                        }
                    }
                }
                Program.HandleComActivation(appUserModelId, invokedArgs ?? string.Empty, inputMap);
            }
            catch (Exception ex)
            {
                Program.Log("Activate exception: " + ex);
            }
        }
    }

    [ComVisible(true)]
    public class ActivatorClassFactory : IClassFactory
    {
        private static readonly Guid IID_IUnknown = new Guid("00000000-0000-0000-C000-000000000046");
        private static readonly Guid IID_INotificationActivationCallback = new Guid("53E31837-6600-4A81-9395-75CFFE746F94");
        private const int S_OK = 0;
        private const int CLASS_E_NOAGGREGATION = unchecked((int)0x80040110);
        private const int E_NOINTERFACE = unchecked((int)0x80004002);

        public int CreateInstance(IntPtr pUnkOuter, ref Guid riid, out IntPtr ppvObject)
        {
            ppvObject = IntPtr.Zero;
            if (pUnkOuter != IntPtr.Zero) return CLASS_E_NOAGGREGATION;

            if (riid == IID_INotificationActivationCallback || riid == IID_IUnknown)
            {
                var instance = new ToastNotificationActivator();
                IntPtr unk = Marshal.GetIUnknownForObject(instance);
                try
                {
                    return Marshal.QueryInterface(unk, ref riid, out ppvObject);
                }
                finally
                {
                    Marshal.Release(unk);
                }
            }
            return E_NOINTERFACE;
        }

        public int LockServer(bool fLock) { return S_OK; }
    }

    public class ToastShowRequest
    {
        public string convId { get; set; }
        public string convTitle { get; set; }
        public string title { get; set; }
        public string line1 { get; set; }
        public string line2 { get; set; }
        public string[] bullets { get; set; }
        public string question { get; set; }
        public string fullText { get; set; }
        public bool isCondensed { get; set; }
        public bool needsReply { get; set; }
        public bool showReplyBox { get; set; }
        public bool? skipWhenActiveConversationFocused { get; set; }
        public bool pinWhenNeedsReply { get; set; }
        public int retractSeconds { get; set; }
    }

    public class FluentToastWindow : Window
    {
        private readonly string _convId;
        private readonly string _convTitle;
        private readonly bool _isPinned;
        private readonly int _retractSeconds;
        private readonly Action<FluentToastWindow> _onClosedCallback;

        private TextBox _replyBox;
        private TextBlock _placeholder;
        private TextBlock _errorLabel;
        private Button _sendBtn;
        private Border _progressBar;
        private Border _progressTrack;
        private StackPanel _summaryPanel;
        private ScrollViewer _fullTextViewer;
        private Button _toggleFullBtn;
        private bool _isExpanded;
        private TranslateTransform _slideTransform;
        private DispatcherTimer _tickTimer;
        private DispatcherTimer _focusWatchTimer;
        private DateTime _shownAtUtc;
        private DateTime _lastTickUtc;
        private double _remainingMs;
        private double _totalMs;
        private bool _isClosing;
        private bool _sending;
        private bool _submitted;

        private const int GWL_EXSTYLE = -20;
        private const int WS_EX_TOOLWINDOW = 0x00000080;

        [DllImport("user32.dll")]
        private static extern int GetWindowLong(IntPtr hWnd, int nIndex);

        [DllImport("user32.dll")]
        private static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);

        public string ConvId { get { return _convId; } }
        public bool IsSending { get { return _sending; } }
        public bool HasUnsentDraft { get { return !_submitted && _replyBox != null && !string.IsNullOrWhiteSpace(_replyBox.Text); } }
        public bool IsProtected { get { return _isPinned || _sending || HasUnsentDraft || _isExpanded; } }
        public string DraftText { get { return (_replyBox != null && !_submitted) ? (_replyBox.Text ?? string.Empty) : string.Empty; } }

        public void RestoreDraft(string draft)
        {
            if (_replyBox != null && !string.IsNullOrEmpty(draft))
            {
                _replyBox.Text = draft;
                _replyBox.CaretIndex = draft.Length;
                if (_placeholder != null) _placeholder.Visibility = Visibility.Collapsed;
            }
        }

        public FluentToastWindow(ToastShowRequest req, string iconPath, Action<FluentToastWindow> onClosed)
        {
            _convId = req.convId ?? string.Empty;
            _convTitle = (req.convTitle ?? string.Empty).Trim();
            _isPinned = req.pinWhenNeedsReply && req.needsReply;
            _retractSeconds = req.retractSeconds > 0 ? req.retractSeconds : 15;
            _totalMs = _retractSeconds * 1000.0;
            _remainingMs = _totalMs;
            _onClosedCallback = onClosed;
            _shownAtUtc = DateTime.UtcNow;

            WindowStyle = WindowStyle.None;
            AllowsTransparency = true;
            Background = Brushes.Transparent;
            Topmost = true;
            ShowInTaskbar = false;
            ShowActivated = false;
            ResizeMode = ResizeMode.NoResize;
            Width = 404;
            SizeToContent = SizeToContent.Height;
            FontFamily = new FontFamily("Microsoft YaHei UI, Segoe UI");

            _slideTransform = new TranslateTransform(38, 0);
            Opacity = 0;

            BuildUi(req, iconPath);

            SourceInitialized += (s, e) =>
            {
                try
                {
                    var hwnd = new WindowInteropHelper(this).Handle;
                    int exStyle = GetWindowLong(hwnd, GWL_EXSTYLE);
                    SetWindowLong(hwnd, GWL_EXSTYLE, exStyle | WS_EX_TOOLWINDOW);
                }
                catch { }
            };

            Loaded += (s, e) =>
            {
                ToastCardManager.RepositionAll();
                PlaySlideIn();
                if (!_isPinned)
                {
                    StartCountdown();
                }
                if (req.skipWhenActiveConversationFocused != false && !string.IsNullOrWhiteSpace(_convTitle))
                {
                    StartFocusWatcher();
                }
            };

            Closed += (s, e) =>
            {
                if (_tickTimer != null) _tickTimer.Stop();
                if (_focusWatchTimer != null) _focusWatchTimer.Stop();
                if (_onClosedCallback != null) _onClosedCallback(this);
            };
        }

        private void BuildUi(ToastShowRequest req, string iconPath)
        {
            var outer = new Border
            {
                Margin = new Thickness(10, 6, 12, 10),
                CornerRadius = new CornerRadius(10),
                Background = new SolidColorBrush(Color.FromArgb(245, 31, 31, 36)),
                BorderBrush = new SolidColorBrush(req.needsReply
                    ? Color.FromArgb(220, 96, 165, 250)
                    : Color.FromArgb(200, 66, 66, 76)),
                BorderThickness = new Thickness(1),
                RenderTransform = _slideTransform,
                Effect = new DropShadowEffect
                {
                    Color = Colors.Black,
                    BlurRadius = 18,
                    ShadowDepth = 4,
                    Opacity = 0.45
                }
            };

            var rootGrid = new Grid();
            rootGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            rootGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var contentStack = new StackPanel
            {
                Margin = new Thickness(14, 11, 14, 12)
            };

            // Header row: icon + Antigravity + status pill + close X
            var headerGrid = new Grid { Margin = new Thickness(0, 0, 0, 7) };
            headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            if (!string.IsNullOrEmpty(iconPath) && File.Exists(iconPath))
            {
                try
                {
                    var bmp = new BitmapImage();
                    bmp.BeginInit();
                    bmp.UriSource = new Uri(iconPath, UriKind.Absolute);
                    bmp.CacheOption = BitmapCacheOption.OnLoad;
                    bmp.EndInit();
                    var img = new Image
                    {
                        Source = bmp,
                        Width = 16,
                        Height = 16,
                        Margin = new Thickness(0, 0, 7, 0),
                        VerticalAlignment = VerticalAlignment.Center
                    };
                    RenderOptions.SetBitmapScalingMode(img, BitmapScalingMode.HighQuality);
                    Grid.SetColumn(img, 0);
                    headerGrid.Children.Add(img);
                }
                catch { }
            }

            var appName = new TextBlock
            {
                Text = "Antigravity",
                Foreground = new SolidColorBrush(Color.FromRgb(212, 212, 220)),
                FontSize = 12,
                VerticalAlignment = VerticalAlignment.Center
            };
            Grid.SetColumn(appName, 1);
            headerGrid.Children.Add(appName);

            var badgeText = _isPinned ? "待回复" : (_retractSeconds + "s 后收起");
            var badge = new Border
            {
                CornerRadius = new CornerRadius(4),
                Padding = new Thickness(6, 1.5, 6, 1.5),
                Margin = new Thickness(0, 0, 8, 0),
                VerticalAlignment = VerticalAlignment.Center,
                Background = new SolidColorBrush(_isPinned
                    ? Color.FromArgb(48, 96, 165, 250)
                    : Color.FromArgb(32, 255, 255, 255)),
                Child = new TextBlock
                {
                    Text = badgeText,
                    FontSize = 10.5,
                    Foreground = new SolidColorBrush(_isPinned
                        ? Color.FromRgb(147, 197, 253)
                        : Color.FromRgb(161, 161, 174))
                }
            };
            Grid.SetColumn(badge, 2);
            headerGrid.Children.Add(badge);

            var closeBtn = CreateFlatButton("✕", 24, 22, 11.5);
            closeBtn.ToolTip = "关闭";
            closeBtn.Click += (s, e) =>
            {
                e.Handled = true;
                DismissAnimated();
            };
            Grid.SetColumn(closeBtn, 3);
            headerGrid.Children.Add(closeBtn);
            contentStack.Children.Add(headerGrid);

            // Clickable body region (focuses Antigravity window when clicking summary)
            var bodyContainer = new StackPanel();

            if (!string.IsNullOrWhiteSpace(req.title))
            {
                var titleBlock = new TextBlock
                {
                    Text = req.title,
                    Foreground = Brushes.White,
                    FontSize = 13.5,
                    FontWeight = FontWeights.SemiBold,
                    TextWrapping = TextWrapping.Wrap,
                    Cursor = Cursors.Hand,
                    Margin = new Thickness(0, 0, 0, 6)
                };
                titleBlock.MouseLeftButtonUp += (s, e) =>
                {
                    Program.FocusAntigravityWindow();
                    DismissAnimated();
                };
                bodyContainer.Children.Add(titleBlock);
            }

            _summaryPanel = new StackPanel
            {
                Cursor = Cursors.Hand,
                Background = Brushes.Transparent
            };
            _summaryPanel.MouseLeftButtonUp += (s, e) =>
            {
                Program.FocusAntigravityWindow();
                DismissAnimated();
            };

            bool hasBullets = req.bullets != null && req.bullets.Length > 0;
            bool hasQuestion = !string.IsNullOrWhiteSpace(req.question);

            if (!string.IsNullOrWhiteSpace(req.line1))
            {
                _summaryPanel.Children.Add(new TextBlock
                {
                    Text = req.line1,
                    Foreground = new SolidColorBrush(Color.FromRgb(244, 244, 248)),
                    FontSize = 12.5,
                    LineHeight = 18.5,
                    TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(0, 0, 0, (hasBullets || hasQuestion || !string.IsNullOrWhiteSpace(req.line2)) ? 5 : 0)
                });
            }

            if (hasBullets)
            {
                for (int i = 0; i < req.bullets.Length && i < 4; i++)
                {
                    string b = (req.bullets[i] ?? string.Empty).Trim();
                    if (string.IsNullOrWhiteSpace(b)) continue;
                    _summaryPanel.Children.Add(new TextBlock
                    {
                        Text = "• " + b,
                        Foreground = new SolidColorBrush(Color.FromRgb(212, 212, 222)),
                        FontSize = 12,
                        LineHeight = 17.5,
                        TextWrapping = TextWrapping.Wrap,
                        Margin = new Thickness(2, 0, 0, (i < req.bullets.Length - 1 || hasQuestion) ? 3 : 0)
                    });
                }
            }
            else if (!string.IsNullOrWhiteSpace(req.line2))
            {
                _summaryPanel.Children.Add(new TextBlock
                {
                    Text = req.line2,
                    Foreground = new SolidColorBrush(req.needsReply
                        ? Color.FromRgb(147, 197, 253)
                        : Color.FromRgb(212, 212, 222)),
                    FontSize = 12,
                    LineHeight = 17.5,
                    TextWrapping = TextWrapping.Wrap
                });
            }

            if (hasQuestion)
            {
                _summaryPanel.Children.Add(new TextBlock
                {
                    Text = "💬 " + req.question.Trim(),
                    Foreground = new SolidColorBrush(Color.FromRgb(147, 197, 253)),
                    FontSize = 12,
                    FontWeight = FontWeights.Medium,
                    LineHeight = 17.5,
                    TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(0, 5, 0, 0)
                });
            }

            bodyContainer.Children.Add(_summaryPanel);

            // Optional expandable full-text viewer for condensed long replies
            if (req.isCondensed && !string.IsNullOrWhiteSpace(req.fullText))
            {
                _fullTextViewer = new ScrollViewer
                {
                    Visibility = Visibility.Collapsed,
                    MaxHeight = 260,
                    VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                    HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
                    Background = new SolidColorBrush(Color.FromArgb(55, 0, 0, 0)),
                    Padding = new Thickness(9, 7, 9, 7),
                    Margin = new Thickness(0, 2, 0, 0),
                    Content = new TextBlock
                    {
                        Text = req.fullText.Trim(),
                        Foreground = new SolidColorBrush(Color.FromRgb(236, 236, 244)),
                        FontSize = 12,
                        LineHeight = 18,
                        TextWrapping = TextWrapping.Wrap
                    }
                };
                bodyContainer.Children.Add(_fullTextViewer);

                _toggleFullBtn = new Button
                {
                    Content = "展开全文 ▾",
                    HorizontalAlignment = HorizontalAlignment.Left,
                    Margin = new Thickness(0, 5, 0, 0),
                    Padding = new Thickness(6, 2, 6, 2),
                    FontSize = 11,
                    Foreground = new SolidColorBrush(Color.FromRgb(147, 197, 253)),
                    Background = Brushes.Transparent,
                    BorderThickness = new Thickness(0),
                    Cursor = Cursors.Hand
                };
                ApplyRoundedButtonTemplate(_toggleFullBtn, Color.FromArgb(0, 0, 0, 0), Color.FromArgb(32, 147, 197, 253), Color.FromArgb(52, 147, 197, 253));
                _toggleFullBtn.Click += (s, e) =>
                {
                    e.Handled = true;
                    _isExpanded = !_isExpanded;
                    _summaryPanel.Visibility = _isExpanded ? Visibility.Collapsed : Visibility.Visible;
                    _fullTextViewer.Visibility = _isExpanded ? Visibility.Visible : Visibility.Collapsed;
                    _toggleFullBtn.Content = _isExpanded ? "收起概括 ▴" : "展开全文 ▾";
                    Dispatcher.BeginInvoke(DispatcherPriority.Loaded, new Action(() => ToastCardManager.RepositionAll()));
                };
                bodyContainer.Children.Add(_toggleFullBtn);
            }

            contentStack.Children.Add(bodyContainer);

            // Inline reply input + Reply button
            if (req.showReplyBox && !string.IsNullOrWhiteSpace(_convId))
            {
                var inputGrid = new Grid { Margin = new Thickness(0, 10, 0, 0) };
                inputGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                inputGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var inputBorder = new Border
                {
                    CornerRadius = new CornerRadius(6),
                    Background = new SolidColorBrush(Color.FromRgb(22, 22, 27)),
                    BorderBrush = new SolidColorBrush(Color.FromRgb(64, 64, 74)),
                    BorderThickness = new Thickness(1),
                    Padding = new Thickness(8, 5, 8, 5),
                    Margin = new Thickness(0, 0, 8, 0)
                };

                var boxGrid = new Grid();
                _placeholder = new TextBlock
                {
                    Text = "回复 Antigravity...（Enter 发送，Shift+Enter 换行）",
                    Foreground = new SolidColorBrush(Color.FromRgb(125, 125, 138)),
                    FontSize = 11.5,
                    VerticalAlignment = VerticalAlignment.Center,
                    IsHitTestVisible = false,
                    TextTrimming = TextTrimming.CharacterEllipsis
                };

                _replyBox = new TextBox
                {
                    Background = Brushes.Transparent,
                    BorderThickness = new Thickness(0),
                    Foreground = Brushes.White,
                    CaretBrush = Brushes.White,
                    FontSize = 12.5,
                    AcceptsReturn = true,
                    TextWrapping = TextWrapping.Wrap,
                    MaxHeight = 76,
                    VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                    VerticalContentAlignment = VerticalAlignment.Center,
                    Padding = new Thickness(0)
                };

                _replyBox.GotFocus += (s, e) =>
                {
                    inputBorder.BorderBrush = new SolidColorBrush(Color.FromRgb(96, 165, 250));
                };
                _replyBox.LostFocus += (s, e) =>
                {
                    inputBorder.BorderBrush = new SolidColorBrush(Color.FromRgb(64, 64, 74));
                };
                _replyBox.TextChanged += (s, e) =>
                {
                    _placeholder.Visibility = string.IsNullOrEmpty(_replyBox.Text)
                        ? Visibility.Visible
                        : Visibility.Collapsed;
                };
                _replyBox.SizeChanged += (s, e) =>
                {
                    ToastCardManager.RepositionAll();
                };
                _replyBox.PreviewKeyDown += (s, e) =>
                {
                    if (e.Key == Key.Escape)
                    {
                        e.Handled = true;
                        DismissAnimated();
                        return;
                    }
                    // Enter sends immediately (IME composition reports Key.ImeProcessed, so Chinese Pinyin won't misfire!)
                    // Shift+Enter inserts a newline naturally via AcceptsReturn=true
                    if (e.Key == Key.Return && (Keyboard.Modifiers & ModifierKeys.Shift) == 0)
                    {
                        e.Handled = true;
                        SubmitReply();
                    }
                };

                boxGrid.Children.Add(_placeholder);
                boxGrid.Children.Add(_replyBox);
                inputBorder.Child = boxGrid;

                Grid.SetColumn(inputBorder, 0);
                inputGrid.Children.Add(inputBorder);

                _sendBtn = new Button
                {
                    Content = "回复",
                    Height = 30,
                    MinWidth = 54,
                    Padding = new Thickness(12, 0, 12, 0),
                    VerticalAlignment = VerticalAlignment.Bottom,
                    Foreground = Brushes.White,
                    FontSize = 12,
                    Cursor = Cursors.Hand,
                    Background = new SolidColorBrush(Color.FromRgb(56, 56, 66)),
                    BorderBrush = new SolidColorBrush(Color.FromRgb(82, 82, 96)),
                    BorderThickness = new Thickness(1)
                };
                ApplyRoundedButtonTemplate(_sendBtn, Color.FromRgb(56, 56, 66), Color.FromRgb(74, 74, 88), Color.FromRgb(44, 44, 54));
                _sendBtn.Click += (s, e) =>
                {
                    e.Handled = true;
                    SubmitReply();
                };

                Grid.SetColumn(_sendBtn, 1);
                inputGrid.Children.Add(_sendBtn);

                contentStack.Children.Add(inputGrid);

                _errorLabel = new TextBlock
                {
                    Visibility = Visibility.Collapsed,
                    Foreground = new SolidColorBrush(Color.FromRgb(248, 113, 113)),
                    FontSize = 11,
                    TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(2, 5, 0, 0)
                };
                contentStack.Children.Add(_errorLabel);
            }

            Grid.SetRow(contentStack, 0);
            rootGrid.Children.Add(contentStack);

            // Subtle countdown progress bar along bottom edge for auto-retract cards
            if (!_isPinned)
            {
                _progressTrack = new Border
                {
                    Height = 2.5,
                    CornerRadius = new CornerRadius(0, 0, 10, 10),
                    Background = new SolidColorBrush(Color.FromArgb(24, 255, 255, 255)),
                    HorizontalAlignment = HorizontalAlignment.Stretch,
                    ClipToBounds = true
                };
                _progressBar = new Border
                {
                    Height = 2.5,
                    HorizontalAlignment = HorizontalAlignment.Left,
                    Background = new SolidColorBrush(Color.FromArgb(140, 147, 197, 253)),
                    Width = 360
                };
                _progressTrack.Child = _progressBar;
                Grid.SetRow(_progressTrack, 1);
                rootGrid.Children.Add(_progressTrack);
            }

            outer.Child = rootGrid;
            Content = outer;
        }

        private static Button CreateFlatButton(string text, double width, double height, double fontSize)
        {
            var btn = new Button
            {
                Content = text,
                Width = width,
                Height = height,
                FontSize = fontSize,
                Foreground = new SolidColorBrush(Color.FromRgb(180, 180, 190)),
                Background = Brushes.Transparent,
                BorderThickness = new Thickness(0),
                Cursor = Cursors.Hand
            };
            ApplyRoundedButtonTemplate(btn, Color.FromArgb(0, 0, 0, 0), Color.FromArgb(40, 255, 255, 255), Color.FromArgb(60, 255, 255, 255));
            return btn;
        }

        private static void ApplyRoundedButtonTemplate(Button btn, Color normal, Color hover, Color pressed)
        {
            var template = new ControlTemplate(typeof(Button));
            var borderFactory = new FrameworkElementFactory(typeof(Border), "bd");
            borderFactory.SetValue(Border.CornerRadiusProperty, new CornerRadius(6));
            borderFactory.SetValue(Border.BackgroundProperty, new SolidColorBrush(normal));
            borderFactory.SetValue(Border.BorderBrushProperty, new TemplateBindingExtension(Button.BorderBrushProperty));
            borderFactory.SetValue(Border.BorderThicknessProperty, new TemplateBindingExtension(Button.BorderThicknessProperty));
            borderFactory.SetValue(Border.PaddingProperty, new TemplateBindingExtension(Button.PaddingProperty));

            var cpFactory = new FrameworkElementFactory(typeof(ContentPresenter));
            cpFactory.SetValue(ContentPresenter.HorizontalAlignmentProperty, HorizontalAlignment.Center);
            cpFactory.SetValue(ContentPresenter.VerticalAlignmentProperty, VerticalAlignment.Center);
            borderFactory.AppendChild(cpFactory);
            template.VisualTree = borderFactory;

            var hoverTrigger = new Trigger { Property = UIElement.IsMouseOverProperty, Value = true };
            hoverTrigger.Setters.Add(new Setter(Border.BackgroundProperty, new SolidColorBrush(hover), "bd"));
            template.Triggers.Add(hoverTrigger);

            var pressTrigger = new Trigger { Property = Button.IsPressedProperty, Value = true };
            pressTrigger.Setters.Add(new Setter(Border.BackgroundProperty, new SolidColorBrush(pressed), "bd"));
            template.Triggers.Add(pressTrigger);

            btn.Template = template;
        }

        private void PlaySlideIn()
        {
            var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
            var slideAnim = new DoubleAnimation(38, 0, TimeSpan.FromMilliseconds(220)) { EasingFunction = ease };
            var fadeAnim = new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(200)) { EasingFunction = ease };
            _slideTransform.BeginAnimation(TranslateTransform.XProperty, slideAnim);
            BeginAnimation(OpacityProperty, fadeAnim);
        }

        private void StartFocusWatcher()
        {
            _focusWatchTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(350) };
            _focusWatchTimer.Tick += (s, e) =>
            {
                if (_isClosing || _submitted) return;
                // Brief 600ms grace period right after slide-in
                if ((DateTime.UtcNow - _shownAtUtc).TotalMilliseconds < 600) return;
                // Never retract while the user is actively typing in this card's own input box
                if (_replyBox != null && (_replyBox.IsKeyboardFocused || !string.IsNullOrEmpty(_replyBox.Text))) return;

                if (Program.IsConversationFocusedInAntigravity(_convTitle))
                {
                    Program.Log("Auto-retracting card because user focused conversation: " + _convTitle);
                    _focusWatchTimer.Stop();
                    DismissAnimated();
                }
            };
            _focusWatchTimer.Start();
        }

        private void StartCountdown()
        {
            _lastTickUtc = DateTime.UtcNow;
            _tickTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(50) };
            _tickTimer.Tick += (s, e) =>
            {
                DateTime now = DateTime.UtcNow;
                double elapsedMs = (now - _lastTickUtc).TotalMilliseconds;
                _lastTickUtc = now;

                if (_isClosing || _submitted || _sending) return;

                // Pause countdown while hovering, expanded, typing, or input box has text/error
                bool isInteracting = IsMouseOver
                    || _isExpanded
                    || (_errorLabel != null && _errorLabel.Visibility == Visibility.Visible)
                    || (_replyBox != null && (_replyBox.IsKeyboardFocused || !string.IsNullOrEmpty(_replyBox.Text)));

                if (isInteracting) return;

                if (elapsedMs < 0) elapsedMs = 0;
                if (elapsedMs > 250) elapsedMs = 250;

                _remainingMs -= elapsedMs;
                if (_progressBar != null && _progressTrack != null && _progressTrack.ActualWidth > 0)
                {
                    double ratio = Math.Max(0, _remainingMs / _totalMs);
                    _progressBar.Width = _progressTrack.ActualWidth * ratio;
                }

                if (_remainingMs <= 0)
                {
                    _tickTimer.Stop();
                    DismissAnimated();
                }
            };
            _tickTimer.Start();
        }

        private void SubmitReply()
        {
            if (_submitted || _sending || _isClosing) return;
            string text = _replyBox != null ? (_replyBox.Text ?? string.Empty).Trim() : string.Empty;
            if (string.IsNullOrWhiteSpace(text))
            {
                // Empty input: keep card open and focus input instead of accidentally closing
                if (_replyBox != null) _replyBox.Focus();
                return;
            }

            _sending = true;
            if (_tickTimer != null) _tickTimer.Stop();
            if (_errorLabel != null)
            {
                _errorLabel.Text = string.Empty;
                _errorLabel.Visibility = Visibility.Collapsed;
            }
            if (_replyBox != null) _replyBox.IsEnabled = false;
            if (_sendBtn != null)
            {
                _sendBtn.IsEnabled = false;
                _sendBtn.Content = "发送中...";
            }

            string targetConv = _convId;
            ThreadPool.QueueUserWorkItem(_ =>
            {
                var res = Program.SendReplyToConversation(targetConv, text);
                Dispatcher.BeginInvoke(new Action(() =>
                {
                    if (_isClosing) return;
                    _sending = false;
                    if (res.Ok)
                    {
                        _submitted = true;
                        ToastCardManager.ShowPendingForConversation(targetConv);
                        if (_sendBtn != null) _sendBtn.Content = "已发送";
                        var closeDelay = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(320) };
                        closeDelay.Tick += (s, e) =>
                        {
                            closeDelay.Stop();
                            DismissAnimated();
                        };
                        closeDelay.Start();
                    }
                    else
                    {
                        // Preserve user draft and allow immediate retry
                        if (_replyBox != null)
                        {
                            _replyBox.IsEnabled = true;
                            _replyBox.Focus();
                        }
                        if (_sendBtn != null)
                        {
                            _sendBtn.IsEnabled = true;
                            _sendBtn.Content = "重试";
                        }
                        if (_errorLabel != null)
                        {
                            string errMsg = string.IsNullOrWhiteSpace(res.Error) ? "未知错误" : res.Error;
                            if (errMsg.Length > 80) errMsg = errMsg.Substring(0, 80) + "...";
                            _errorLabel.Text = "发送失败：" + errMsg;
                            _errorLabel.Visibility = Visibility.Visible;
                            ToastCardManager.RepositionAll();
                        }
                    }
                }));
            });
        }

        public void DismissAnimated()
        {
            if (_isClosing) return;
            _isClosing = true;
            if (_tickTimer != null) _tickTimer.Stop();
            if (_focusWatchTimer != null) _focusWatchTimer.Stop();

            var ease = new CubicEase { EasingMode = EasingMode.EaseIn };
            var slideAnim = new DoubleAnimation(0, 48, TimeSpan.FromMilliseconds(220)) { EasingFunction = ease };
            var fadeAnim = new DoubleAnimation(Opacity, 0, TimeSpan.FromMilliseconds(200)) { EasingFunction = ease };
            fadeAnim.Completed += (s, e) =>
            {
                try { Close(); } catch { }
            };
            _slideTransform.BeginAnimation(TranslateTransform.XProperty, slideAnim);
            BeginAnimation(OpacityProperty, fadeAnim);
        }
    }

    internal static class ToastCardManager
    {
        private const int MaxCards = 6;
        private static readonly List<FluentToastWindow> ActiveCards = new List<FluentToastWindow>();
        private static readonly List<KeyValuePair<ToastShowRequest, string>> PendingCards =
            new List<KeyValuePair<ToastShowRequest, string>>();

        private static void Defer(ToastShowRequest req, string iconPath)
        {
            RemovePendingForConversation(req.convId);
            PendingCards.Add(new KeyValuePair<ToastShowRequest, string>(req, iconPath));
        }

        private static void RemovePendingForConversation(string convId)
        {
            if (string.IsNullOrWhiteSpace(convId)) return;
            PendingCards.RemoveAll(p => string.Equals(p.Key.convId, convId, StringComparison.OrdinalIgnoreCase));
        }

        private static void ShowPendingWhen(Predicate<KeyValuePair<ToastShowRequest, string>> match)
        {
            int index = PendingCards.FindIndex(match);
            if (index < 0) return;
            var pending = PendingCards[index];
            PendingCards.RemoveAt(index);
            ShowCard(pending.Key, pending.Value);
        }

        public static void ShowPendingForConversation(string convId)
        {
            if (string.IsNullOrWhiteSpace(convId)) return;
            ShowPendingWhen(p => string.Equals(p.Key.convId, convId, StringComparison.OrdinalIgnoreCase));
        }

        public static void ShowCard(ToastShowRequest req, string iconPath)
        {
            if (Application.Current == null) return;
            var dispatcher = Application.Current.Dispatcher;
            Action show = () =>
            {
                try
                {
                    RemovePendingForConversation(req.convId);
                    string carriedDraft = null;
                    if (!string.IsNullOrWhiteSpace(req.convId))
                    {
                        for (int i = ActiveCards.Count - 1; i >= 0; i--)
                        {
                            if (string.Equals(ActiveCards[i].ConvId, req.convId, StringComparison.OrdinalIgnoreCase))
                            {
                                if (ActiveCards[i].IsSending)
                                {
                                    Defer(req, iconPath);
                                    return;
                                }
                                // Preserve any unsent draft and transfer it cleanly into the refreshed card (no duplicate cards!)
                                if (ActiveCards[i].HasUnsentDraft && string.IsNullOrEmpty(carriedDraft))
                                {
                                    carriedDraft = ActiveCards[i].DraftText;
                                }
                                var old = ActiveCards[i];
                                ActiveCards.RemoveAt(i);
                                try { old.Close(); } catch { }
                            }
                        }
                    }

                    // Cap normal cards at 3, preferring to evict unprotected cards first, and NEVER evict a card with an unsent draft or active send
                    while (ActiveCards.Count >= 3)
                    {
                        int evictIdx = -1;
                        for (int i = 0; i < ActiveCards.Count; i++)
                        {
                            if (!ActiveCards[i].IsProtected)
                            {
                                evictIdx = i;
                                break;
                            }
                        }
                        if (evictIdx >= 0)
                        {
                            var victim = ActiveCards[evictIdx];
                            ActiveCards.RemoveAt(evictIdx);
                            try { victim.Close(); } catch { }
                        }
                        else if (ActiveCards.Count >= MaxCards)
                        {
                            // At hard cap of 6, only evict an oldest pinned card that has NO unsent draft and is NOT sending
                            int safeVictim = -1;
                            for (int i = 0; i < ActiveCards.Count; i++)
                            {
                                if (!ActiveCards[i].HasUnsentDraft && !ActiveCards[i].IsSending)
                                {
                                    safeVictim = i;
                                    break;
                                }
                            }
                            if (safeVictim >= 0)
                            {
                                var victim = ActiveCards[safeVictim];
                                ActiveCards.RemoveAt(safeVictim);
                                try { victim.Close(); } catch { }
                            }
                            else
                            {
                                Defer(req, iconPath);
                                return;
                            }
                        }
                        else
                        {
                            break;
                        }
                    }

                    if (!string.IsNullOrEmpty(carriedDraft))
                    {
                        req.showReplyBox = true;
                    }
                    var win = new FluentToastWindow(req, iconPath, closedWin =>
                    {
                        if (!ActiveCards.Remove(closedWin)) return;
                        RepositionAll();
                        if (ActiveCards.Count < MaxCards)
                        {
                            ShowPendingWhen(p => !ActiveCards.Exists(w =>
                                w.IsSending && string.Equals(w.ConvId, p.Key.convId, StringComparison.OrdinalIgnoreCase)));
                        }
                    });
                    if (!string.IsNullOrEmpty(carriedDraft))
                    {
                        win.RestoreDraft(carriedDraft);
                    }
                    ActiveCards.Add(win);
                    win.Show();
                    RepositionAll();
                }
                catch (Exception ex)
                {
                    Program.Log("ShowCard error: " + ex);
                }
            };
            if (dispatcher.CheckAccess()) show();
            else dispatcher.BeginInvoke(show);
        }

        public static void RepositionAll()
        {
            try
            {
                Rect workArea = SystemParameters.WorkArea;
                double bottomY = workArea.Bottom - 8;
                for (int i = ActiveCards.Count - 1; i >= 0; i--)
                {
                    var w = ActiveCards[i];
                    double h = w.ActualHeight > 0 ? w.ActualHeight : 140;
                    w.Left = workArea.Right - w.Width - 6;
                    w.Top = Math.Max(workArea.Top + 8, bottomY - h);
                    bottomY = w.Top - 2;
                }
            }
            catch { }
        }
    }

    internal static class Program
    {
        public const string Aumid = "Antigravity.TaskNotify";
        public const string ClsidString = "{A7D4E891-4C2B-4F3E-9A1D-8B6E2F5C3019}";
        public static readonly Guid ActivatorClsid = new Guid("A7D4E891-4C2B-4F3E-9A1D-8B6E2F5C3019");

        private const uint CLSCTX_LOCAL_SERVER = 0x4;
        private const uint REGCLS_MULTIPLEUSE = 0x1;
        private const int SW_RESTORE = 9;
        private const int SW_SHOW = 5;

        private static readonly object LogLock = new object();
        private static string _baseDir;
        private static string _pluginRoot;
        private static string _iconPath;
        private static string _logPath;
        private static string _statePath;
        private static bool _isToastFallbackMode;
        private static readonly ManualResetEventSlim _fallbackHandled = new ManualResetEventSlim(false);
        private static ActivatorClassFactory _factoryRef;
        private static uint _regCookie;
        private static HttpListener _httpListener;
        private static int _httpPort;
        private static string _httpToken;
        private static volatile bool _stopping;

        [DllImport("ole32.dll")]
        private static extern int CoRegisterClassObject(
            ref Guid rclsid,
            [MarshalAs(UnmanagedType.IUnknown)] object pUnk,
            uint dwClsContext,
            uint flags,
            out uint lpdwRegister);

        [DllImport("ole32.dll")]
        private static extern int CoRevokeClassObject(uint dwRegister);

        [DllImport("user32.dll")]
        private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        [DllImport("user32.dll")]
        private static extern bool IsIconic(IntPtr hWnd);

        [DllImport("user32.dll")]
        private static extern bool SetForegroundWindow(IntPtr hWnd);

        [DllImport("user32.dll")]
        private static extern bool AllowSetForegroundWindow(int dwProcessId);

        [DllImport("user32.dll")]
        private static extern IntPtr GetForegroundWindow();

        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetWindowText(IntPtr hWnd, StringBuilder sb, int maxCount);

        public static bool IsConversationFocusedInAntigravity(string convTitle)
        {
            if (string.IsNullOrWhiteSpace(convTitle)) return false;
            try
            {
                IntPtr fg = GetForegroundWindow();
                if (fg == IntPtr.Zero) return false;
                uint pid;
                GetWindowThreadProcessId(fg, out pid);
                if (pid == 0) return false;

                using (var proc = Process.GetProcessById((int)pid))
                {
                    if (!string.Equals(proc.ProcessName, "Antigravity", StringComparison.OrdinalIgnoreCase))
                        return false;
                }

                var sb = new StringBuilder(512);
                GetWindowText(fg, sb, sb.Capacity);
                string rawWin = sb.ToString().Trim();
                if (string.IsNullOrWhiteSpace(rawWin)) return false;

                string convT = convTitle.Trim();
                bool wasTruncated = rawWin.EndsWith("...") || rawWin.EndsWith("…");

                // Antigravity truncates window title at ~25 chars + "...", e.g.:
                //   "插件 - Outside of Project"
                //   "弹窗快捷回复插件 - Outside of Pro..."
                //   "Wallpaper Engine 导入华为平板 -..."  (truncated right after " -", no trailing space!)
                string winMain = rawWin;
                int sepIdx = rawWin.IndexOf(" - ", StringComparison.Ordinal);
                if (sepIdx > 0)
                {
                    winMain = rawWin.Substring(0, sepIdx).Trim();
                }

                string cleanMain = winMain.TrimEnd('.', '…', ' ');
                if (wasTruncated && (cleanMain.EndsWith(" -") || cleanMain.EndsWith(" —") || cleanMain.EndsWith(" –")))
                {
                    cleanMain = cleanMain.Substring(0, cleanMain.Length - 2).TrimEnd();
                }

                string cleanRaw = rawWin.TrimEnd('.', '…', ' ');
                if (wasTruncated && (cleanRaw.EndsWith(" -") || cleanRaw.EndsWith(" —") || cleanRaw.EndsWith(" –")))
                {
                    cleanRaw = cleanRaw.Substring(0, cleanRaw.Length - 2).TrimEnd();
                }

                if (string.Equals(cleanMain, convT, StringComparison.OrdinalIgnoreCase)) return true;
                if (string.Equals(cleanRaw, convT, StringComparison.OrdinalIgnoreCase)) return true;
                if (rawWin.StartsWith(convT + " - ", StringComparison.OrdinalIgnoreCase)) return true;
                if (wasTruncated && rawWin.StartsWith(convT + " -", StringComparison.OrdinalIgnoreCase)) return true;

                if (wasTruncated && cleanMain.Length >= 4 && convT.StartsWith(cleanMain, StringComparison.OrdinalIgnoreCase)) return true;
                if (wasTruncated && cleanRaw.Length >= 4 && convT.StartsWith(cleanRaw, StringComparison.OrdinalIgnoreCase)) return true;
            }
            catch { }
            return false;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct PROCESS_BASIC_INFORMATION
        {
            public IntPtr Reserved1;
            public IntPtr PebBaseAddress;
            public IntPtr Reserved2_0;
            public IntPtr Reserved2_1;
            public IntPtr UniqueProcessId;
            public IntPtr InheritedFromUniqueProcessId;
        }

        [DllImport("ntdll.dll")]
        private static extern int NtQueryInformationProcess(
            IntPtr processHandle,
            int processInformationClass,
            ref PROCESS_BASIC_INFORMATION processInformation,
            int processInformationLength,
            out int returnLength);

        [STAThread]
        public static int Main(string[] args)
        {
            _baseDir = AppDomain.CurrentDomain.BaseDirectory;
            _pluginRoot = Path.GetFullPath(Path.Combine(_baseDir, "..", ".."));
            _iconPath = Path.Combine(_pluginRoot, "assets", "antigravity-icon.png");
            _logPath = Path.Combine(_baseDir, "toast-reply.log");
            _statePath = Path.Combine(_baseDir, "runtime-state.json");

            bool registerOnly = false;
            bool isSidecar = false;
            foreach (string arg in args)
            {
                if (string.Equals(arg, "--register-only", StringComparison.OrdinalIgnoreCase))
                    registerOnly = true;
                else if (string.Equals(arg, "--sidecar", StringComparison.OrdinalIgnoreCase))
                    isSidecar = true;
                else if (string.Equals(arg, "-ToastActivated", StringComparison.OrdinalIgnoreCase))
                    _isToastFallbackMode = true;
            }

            try { EnsureRegistryRegistration(); }
            catch (Exception ex) { Log("Registry registration error: " + ex); }

            if (registerOnly)
            {
                Log("Registered AUMID + COM CLSID only.");
                return 0;
            }

            Mutex singleInstance = null;
            if (isSidecar)
            {
                bool createdNew;
                singleInstance = new Mutex(true, "Local\\AntigravityToastReplyHostSidecar", out createdNew);
                if (!createdNew)
                {
                    Log("Another sidecar instance holds the mutex; waiting briefly...");
                    try
                    {
                        if (!singleInstance.WaitOne(3500))
                        {
                            Log("Exiting duplicate sidecar instance.");
                            return 0;
                        }
                    }
                    catch (AbandonedMutexException) { }
                }
            }

            try
            {
                Guid clsid = ActivatorClsid;
                _factoryRef = new ActivatorClassFactory();
                int hr = CoRegisterClassObject(ref clsid, _factoryRef, CLSCTX_LOCAL_SERVER, REGCLS_MULTIPLEUSE, out _regCookie);
                if (hr < 0)
                {
                    Log("CoRegisterClassObject failed: 0x" + hr.ToString("X8"));
                }

                if (_isToastFallbackMode)
                {
                    Log("Started in -ToastActivated fallback mode.");
                    _fallbackHandled.Wait(TimeSpan.FromSeconds(15));
                    Thread.Sleep(400);
                    return 0;
                }

                StartLocalHttpServer();
                WriteRuntimeState();
                Log("ToastReplyHost sidecar started (PID=" + Process.GetCurrentProcess().Id
                    + ", port=" + _httpPort
                    + ", exe=" + (Environment.GetEnvironmentVariable("ANTIGRAVITY_AGENTAPI_EXE") ?? "<null>") + ")");

                var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
                StartParentWatcher(app);
                app.Run();

                Log("ToastReplyHost shutting down cleanly.");
                return 0;
            }
            catch (Exception ex)
            {
                Log("Fatal error: " + ex);
                return 1;
            }
            finally
            {
                _stopping = true;
                try { if (_httpListener != null) _httpListener.Close(); } catch { }
                if (_regCookie != 0)
                {
                    try { CoRevokeClassObject(_regCookie); } catch { }
                }
                if (!_isToastFallbackMode)
                {
                    try { if (File.Exists(_statePath)) File.Delete(_statePath); } catch { }
                }
                if (singleInstance != null)
                {
                    try { singleInstance.ReleaseMutex(); singleInstance.Dispose(); } catch { }
                }
            }
        }

        private static void StartLocalHttpServer()
        {
            _httpToken = Guid.NewGuid().ToString("N");
            var rnd = new Random();
            for (int attempt = 0; attempt < 20; attempt++)
            {
                int port = rnd.Next(38100, 48900);
                var listener = new HttpListener();
                listener.Prefixes.Add("http://127.0.0.1:" + port + "/");
                try
                {
                    listener.Start();
                    _httpListener = listener;
                    _httpPort = port;
                    var t = new Thread(HttpAcceptLoop) { IsBackground = true };
                    t.Start();
                    return;
                }
                catch
                {
                    try { listener.Close(); } catch { }
                }
            }
            Log("Warning: failed to bind local HTTP listener.");
        }

        private static void HttpAcceptLoop()
        {
            var serializer = new JavaScriptSerializer();
            while (!_stopping && _httpListener != null && _httpListener.IsListening)
            {
                HttpListenerContext ctx = null;
                try
                {
                    ctx = _httpListener.GetContext();
                }
                catch
                {
                    if (_stopping) break;
                    continue;
                }

                try
                {
                    string token = ctx.Request.Headers["X-Toast-Token"];
                    if (!string.Equals(token, _httpToken, StringComparison.Ordinal))
                    {
                        ctx.Response.StatusCode = 401;
                        ctx.Response.Close();
                        continue;
                    }

                    if (string.Equals(ctx.Request.HttpMethod, "GET", StringComparison.OrdinalIgnoreCase)
                        && string.Equals(ctx.Request.Url.AbsolutePath, "/conv-info", StringComparison.OrdinalIgnoreCase))
                    {
                        var q = ParseQueryString(ctx.Request.Url.Query.TrimStart('?'));
                        string cid;
                        q.TryGetValue("convId", out cid);
                        var info = QueryConversationInfo(cid);
                        string respJson = serializer.Serialize(info);
                        byte[] respBytes = Encoding.UTF8.GetBytes(respJson);
                        ctx.Response.ContentType = "application/json; charset=utf-8";
                        ctx.Response.StatusCode = 200;
                        ctx.Response.OutputStream.Write(respBytes, 0, respBytes.Length);
                        ctx.Response.Close();
                    }
                    else if (string.Equals(ctx.Request.HttpMethod, "POST", StringComparison.OrdinalIgnoreCase)
                        && string.Equals(ctx.Request.Url.AbsolutePath, "/show", StringComparison.OrdinalIgnoreCase))
                    {
                        string body;
                        using (var reader = new StreamReader(ctx.Request.InputStream, Encoding.UTF8))
                        {
                            body = reader.ReadToEnd();
                        }
                        var req = serializer.Deserialize<ToastShowRequest>(body);
                        if (req != null)
                        {
                            // Authoritative server-side guard: never show toast for subagent/child conversations
                            if (!string.IsNullOrWhiteSpace(req.convId))
                            {
                                var info = QueryConversationInfo(req.convId);
                                if (info.isSubagent)
                                {
                                    Log("Suppressed subagent popup for convId=" + req.convId + " (parent=" + info.parentConversationId + ")");
                                    byte[] skipBytes = Encoding.UTF8.GetBytes("{\"ok\":true,\"suppressed\":true}");
                                    ctx.Response.ContentType = "application/json";
                                    ctx.Response.StatusCode = 200;
                                    ctx.Response.OutputStream.Write(skipBytes, 0, skipBytes.Length);
                                    ctx.Response.Close();
                                    continue;
                                }
                                if (string.IsNullOrWhiteSpace(req.convTitle) && !string.IsNullOrWhiteSpace(info.title))
                                {
                                    req.convTitle = info.title;
                                }
                            }
                            if (req.skipWhenActiveConversationFocused != false &&
                                !string.IsNullOrWhiteSpace(req.convTitle) && IsConversationFocusedInAntigravity(req.convTitle))
                            {
                                Log("Suppressed popup because user is already focused on: " + req.convTitle);
                                byte[] skipFgBytes = Encoding.UTF8.GetBytes("{\"ok\":true,\"suppressed\":true}");
                                ctx.Response.ContentType = "application/json";
                                ctx.Response.StatusCode = 200;
                                ctx.Response.OutputStream.Write(skipFgBytes, 0, skipFgBytes.Length);
                                ctx.Response.Close();
                                continue;
                            }
                            ToastCardManager.ShowCard(req, _iconPath);
                        }
                        byte[] okBytes = Encoding.UTF8.GetBytes("{\"ok\":true}");
                        ctx.Response.ContentType = "application/json";
                        ctx.Response.StatusCode = 200;
                        ctx.Response.OutputStream.Write(okBytes, 0, okBytes.Length);
                        ctx.Response.Close();
                    }
                    else
                    {
                        ctx.Response.StatusCode = 404;
                        ctx.Response.Close();
                    }
                }
                catch (Exception ex)
                {
                    Log("HTTP request error: " + ex.Message);
                    try
                    {
                        ctx.Response.StatusCode = 500;
                        ctx.Response.Close();
                    }
                    catch { }
                }
            }
        }

        public class ConvInfoDto
        {
            public bool ok { get; set; }
            public bool isSubagent { get; set; }
            public string parentConversationId { get; set; }
            public string title { get; set; }
            public string summary { get; set; }
        }

        public static ConvInfoDto QueryConversationInfo(string convId)
        {
            var dto = new ConvInfoDto { ok = false, isSubagent = false, parentConversationId = "", title = "", summary = "" };
            if (string.IsNullOrWhiteSpace(convId)) return dto;

            string lsAddr = Environment.GetEnvironmentVariable("ANTIGRAVITY_LS_ADDRESS");
            string csrf = Environment.GetEnvironmentVariable("ANTIGRAVITY_CSRF_TOKEN");
            if (string.IsNullOrWhiteSpace(lsAddr) || string.IsNullOrWhiteSpace(csrf)) return dto;

            try
            {
                if (lsAddr.StartsWith("localhost:", StringComparison.OrdinalIgnoreCase))
                {
                    lsAddr = "127.0.0.1:" + lsAddr.Substring("localhost:".Length);
                }

                var req = (HttpWebRequest)WebRequest.Create("http://" + lsAddr + "/product.v1.ConversationService/GetConversation");
                req.Proxy = null;
                req.Method = "POST";
                req.ContentType = "application/json";
                req.Timeout = 1500;
                req.Headers["Connect-Protocol-Version"] = "1";
                req.Headers["x-antigravity-csrf-token"] = csrf;

                byte[] bodyBytes = Encoding.UTF8.GetBytes("{\"conversationId\":\"" + convId.Replace("\\", "\\\\").Replace("\"", "\\\"") + "\"}");
                req.ContentLength = bodyBytes.Length;
                using (var s = req.GetRequestStream())
                {
                    s.Write(bodyBytes, 0, bodyBytes.Length);
                }

                using (var resp = (HttpWebResponse)req.GetResponse())
                using (var reader = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                {
                    string raw = reader.ReadToEnd();
                    var serializer = new JavaScriptSerializer();
                    var obj = serializer.Deserialize<Dictionary<string, object>>(raw);
                    if (obj != null)
                    {
                        dto.ok = true;
                        object metaObj;
                        if (obj.TryGetValue("metadata", out metaObj) && metaObj is Dictionary<string, object>)
                        {
                            var meta = (Dictionary<string, object>)metaObj;
                            object pObj;
                            if (meta.TryGetValue("parentConversationId", out pObj) && pObj != null)
                            {
                                string parentId = pObj.ToString().Trim();
                                if (!string.IsNullOrEmpty(parentId))
                                {
                                    dto.parentConversationId = parentId;
                                    dto.isSubagent = true;
                                }
                            }
                        }
                        object annObj;
                        if (obj.TryGetValue("annotations", out annObj) && annObj is Dictionary<string, object>)
                        {
                            var ann = (Dictionary<string, object>)annObj;
                            object tObj;
                            if (ann.TryGetValue("title", out tObj) && tObj != null)
                            {
                                dto.title = tObj.ToString().Trim();
                            }
                        }
                        object stObj;
                        if (obj.TryGetValue("state", out stObj) && stObj is Dictionary<string, object>)
                        {
                            var st = (Dictionary<string, object>)stObj;
                            object sumObj;
                            if (st.TryGetValue("summary", out sumObj) && sumObj != null)
                            {
                                dto.summary = sumObj.ToString().Trim();
                            }
                        }
                    }
                }
            }
            catch (Exception ex)
            {
                Log("QueryConversationInfo error for " + convId + ": " + ex.Message);
            }
            return dto;
        }

        private static int GetParentProcessId()
        {
            try
            {
                var pbi = new PROCESS_BASIC_INFORMATION();
                int retLen;
                int status = NtQueryInformationProcess(
                    Process.GetCurrentProcess().Handle,
                    0,
                    ref pbi,
                    Marshal.SizeOf(pbi),
                    out retLen);
                if (status == 0) return pbi.InheritedFromUniqueProcessId.ToInt32();
            }
            catch { }
            return -1;
        }

        private static void StartParentWatcher(Application app)
        {
            int parentPid = GetParentProcessId();
            if (parentPid <= 0) return;

            var t = new Thread(() =>
            {
                try
                {
                    using (var parent = Process.GetProcessById(parentPid))
                    {
                        parent.WaitForExit();
                        Log("Parent process (PID=" + parentPid + ") exited; shutting down.");
                        app.Dispatcher.BeginInvoke(new Action(() => app.Shutdown()));
                    }
                }
                catch
                {
                    try { Process.GetProcessById(parentPid); }
                    catch (ArgumentException)
                    {
                        Log("Parent process (PID=" + parentPid + ") no longer exists; shutting down.");
                        app.Dispatcher.BeginInvoke(new Action(() => app.Shutdown()));
                    }
                }
            });
            t.IsBackground = true;
            t.Start();
        }

        private static void EnsureRegistryRegistration()
        {
            string exePath = Process.GetCurrentProcess().MainModule.FileName;
            using (RegistryKey aumidKey = Registry.CurrentUser.CreateSubKey(@"Software\Classes\AppUserModelId\" + Aumid))
            {
                if (aumidKey != null)
                {
                    aumidKey.SetValue("DisplayName", "Antigravity", RegistryValueKind.String);
                    if (File.Exists(_iconPath))
                    {
                        aumidKey.SetValue("IconUri", _iconPath, RegistryValueKind.String);
                    }
                    aumidKey.SetValue("IconBackgroundColor", "0", RegistryValueKind.String);
                    aumidKey.SetValue("CustomActivator", ClsidString, RegistryValueKind.String);
                }
            }

            using (RegistryKey clsidKey = Registry.CurrentUser.CreateSubKey(@"Software\Classes\CLSID\" + ClsidString))
            {
                if (clsidKey != null)
                {
                    clsidKey.SetValue("", "Antigravity Toast Reply Activator", RegistryValueKind.String);
                    using (RegistryKey serverKey = clsidKey.CreateSubKey("LocalServer32"))
                    {
                        if (serverKey != null)
                        {
                            serverKey.SetValue("", "\"" + exePath + "\" -ToastActivated", RegistryValueKind.String);
                        }
                    }
                }
            }
        }

        private static void WriteRuntimeState()
        {
            try
            {
                string json = "{"
                    + "\"pid\":" + Process.GetCurrentProcess().Id + ","
                    + "\"port\":" + _httpPort + ","
                    + "\"token\":\"" + _httpToken + "\","
                    + "\"startedAt\":\"" + DateTime.UtcNow.ToString("o") + "\","
                    + "\"clsid\":\"" + ClsidString + "\","
                    + "\"hasAgentApi\":" + (!string.IsNullOrEmpty(Environment.GetEnvironmentVariable("ANTIGRAVITY_AGENTAPI_EXE")) ? "true" : "false")
                    + "}";
                File.WriteAllText(_statePath, json, Encoding.UTF8);
            }
            catch (Exception ex)
            {
                Log("WriteRuntimeState failed: " + ex.Message);
            }
        }

        public static void HandleComActivation(string appUserModelId, string invokedArgs, Dictionary<string, string> userInput)
        {
            Log("COM activation received: args=" + invokedArgs + ", inputKeys=" + string.Join(",", userInput.Keys));
            var query = ParseQueryString(invokedArgs);
            string action; query.TryGetValue("action", out action);
            string convId; query.TryGetValue("convId", out convId);

            string replyText = null;
            if (userInput.ContainsKey("reply"))
            {
                replyText = (userInput["reply"] ?? string.Empty).Trim();
            }

            if (string.Equals(action, "reply", StringComparison.OrdinalIgnoreCase))
            {
                if (!string.IsNullOrWhiteSpace(replyText) && !string.IsNullOrWhiteSpace(convId))
                {
                    ThreadPool.QueueUserWorkItem(_ =>
                    {
                        try { SendReplyToConversation(convId, replyText); }
                        finally { if (_isToastFallbackMode) _fallbackHandled.Set(); }
                    });
                    return;
                }
            }

            FocusAntigravityWindow();
            if (_isToastFallbackMode) _fallbackHandled.Set();
        }

        public struct SendReplyResult
        {
            public bool Ok;
            public string Error;
        }

        public static SendReplyResult SendReplyToConversation(string convId, string replyText)
        {
            string exe = Environment.GetEnvironmentVariable("ANTIGRAVITY_AGENTAPI_EXE");
            if (string.IsNullOrWhiteSpace(exe) || !File.Exists(exe))
            {
                string msg = "未找到 ANTIGRAVITY_AGENTAPI_EXE";
                Log(msg + ": " + (exe ?? "<null>"));
                return new SendReplyResult { Ok = false, Error = msg };
            }

            try
            {
                string arguments = "agentapi send-message --as-user " + QuoteArg(convId) + " " + QuoteArg(replyText);
                Log("Executing agentapi send-message for convId=" + convId + " (len=" + replyText.Length + ")");

                var psi = new ProcessStartInfo
                {
                    FileName = exe,
                    Arguments = arguments,
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    StandardOutputEncoding = Encoding.UTF8,
                    StandardErrorEncoding = Encoding.UTF8
                };

                var stdoutSb = new StringBuilder();
                var stderrSb = new StringBuilder();
                var stdoutDone = new ManualResetEventSlim(false);
                var stderrDone = new ManualResetEventSlim(false);

                using (var proc = new Process { StartInfo = psi })
                {
                    proc.OutputDataReceived += (s, e) =>
                    {
                        if (e.Data == null) stdoutDone.Set();
                        else stdoutSb.AppendLine(e.Data);
                    };
                    proc.ErrorDataReceived += (s, e) =>
                    {
                        if (e.Data == null) stderrDone.Set();
                        else stderrSb.AppendLine(e.Data);
                    };

                    proc.Start();
                    proc.BeginOutputReadLine();
                    proc.BeginErrorReadLine();

                    if (!proc.WaitForExit(15000))
                    {
                        Log("agentapi timed out after 15s; killing process.");
                        try { proc.Kill(); } catch { }
                        return new SendReplyResult { Ok = false, Error = "发送超时（15 秒），请重试" };
                    }

                    // Flush remaining async output buffers briefly after process exit
                    stdoutDone.Wait(1000);
                    stderrDone.Wait(1000);

                    string stdout = stdoutSb.ToString().Trim();
                    string stderr = stderrSb.ToString().Trim();
                    Log("agentapi exited code=" + proc.ExitCode
                        + (string.IsNullOrWhiteSpace(stdout) ? "" : " stdout=" + stdout)
                        + (string.IsNullOrWhiteSpace(stderr) ? "" : " stderr=" + stderr));

                    if (proc.ExitCode != 0)
                    {
                        return new SendReplyResult
                        {
                            Ok = false,
                            Error = !string.IsNullOrWhiteSpace(stderr) ? stderr : ("返回错误码 " + proc.ExitCode)
                        };
                    }
                    return new SendReplyResult { Ok = true, Error = string.Empty };
                }
            }
            catch (Exception ex)
            {
                Log("SendReplyToConversation error: " + ex);
                return new SendReplyResult { Ok = false, Error = ex.Message };
            }
        }

        private static string QuoteArg(string arg)
        {
            if (arg == null) return "\"\"";
            var sb = new StringBuilder();
            sb.Append('"');
            int backslashes = 0;
            foreach (char c in arg)
            {
                if (c == '\\') backslashes++;
                else if (c == '"')
                {
                    sb.Append('\\', backslashes * 2 + 1);
                    sb.Append('"');
                    backslashes = 0;
                }
                else
                {
                    if (backslashes > 0) { sb.Append('\\', backslashes); backslashes = 0; }
                    sb.Append(c);
                }
            }
            if (backslashes > 0) sb.Append('\\', backslashes * 2);
            sb.Append('"');
            return sb.ToString();
        }

        private static Dictionary<string, string> ParseQueryString(string raw)
        {
            var dict = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            if (string.IsNullOrWhiteSpace(raw)) return dict;
            string[] parts = raw.Split(new[] { '&' }, StringSplitOptions.RemoveEmptyEntries);
            foreach (string part in parts)
            {
                int idx = part.IndexOf('=');
                if (idx > 0)
                {
                    dict[Uri.UnescapeDataString(part.Substring(0, idx))] = Uri.UnescapeDataString(part.Substring(idx + 1));
                }
            }
            return dict;
        }

        public static void FocusAntigravityWindow()
        {
            try
            {
                AllowSetForegroundWindow(-1);
                Process[] procs = Process.GetProcessesByName("Antigravity");
                foreach (var p in procs)
                {
                    try
                    {
                        if (p.MainWindowHandle != IntPtr.Zero)
                        {
                            ShowWindow(p.MainWindowHandle, IsIconic(p.MainWindowHandle) ? SW_RESTORE : SW_SHOW);
                            SetForegroundWindow(p.MainWindowHandle);
                            Log("Focused Antigravity window PID=" + p.Id);
                            return;
                        }
                    }
                    catch { }
                }
            }
            catch (Exception ex)
            {
                Log("FocusAntigravityWindow error: " + ex.Message);
            }
        }

        public static void Log(string message)
        {
            try
            {
                lock (LogLock)
                {
                    if (File.Exists(_logPath))
                    {
                        var fi = new FileInfo(_logPath);
                        if (fi.Length > 262144) File.WriteAllText(_logPath, "", Encoding.UTF8);
                    }
                    File.AppendAllText(
                        _logPath,
                        "[" + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss.fff") + "] " + message + Environment.NewLine,
                        Encoding.UTF8);
                }
            }
            catch { }
        }
    }
}
