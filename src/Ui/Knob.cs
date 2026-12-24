using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace Paddock {
    /// <summary>A name, a slider, a percentage. Double click on the number: back to where it was made to be.</summary>
    public sealed class Knob : Grid {
        readonly Slider slider = new Slider { VerticalAlignment = VerticalAlignment.Center };
        readonly TextBlock number = new TextBlock { TextAlignment = TextAlignment.Right, VerticalAlignment = VerticalAlignment.Center, Cursor = System.Windows.Input.Cursors.Hand };
        readonly TextBlock name = new TextBlock { VerticalAlignment = VerticalAlignment.Center };
        public event Action Moved;

        public Knob() {
            Height = 40;
            ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(118) });
            ColumnDefinitions.Add(new ColumnDefinition());
            ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(62) });
            SetColumn(slider, 1); SetColumn(number, 2);
            Children.Add(name); Children.Add(slider); Children.Add(number);
            slider.ValueChanged += (s, e) => { Print(); Moved?.Invoke(); };
            number.MouseLeftButtonDown += (s, e) => { if (e.ClickCount == 2) Value = Origin; };
        }
        void Print() {
            number.Text = slider.Value.ToString("0") + " %";
            number.Foreground = (Brush)Application.Current.FindResource(Math.Abs(slider.Value - Origin) < 0.5 ? "Dim" : "Sun");
        }
        public string Label { get { return name.Text; } set { name.Text = value; System.Windows.Automation.AutomationProperties.SetName(slider, value); } }
        public double From { get { return slider.Minimum; } set { slider.Minimum = value; } }
        public double To { get { return slider.Maximum; } set { slider.Maximum = value; } }
        public double Origin { get; set; } = 100;
        public string Hint { set { ToolTip = value; } }
        public double Value { get { return slider.Value; } set { slider.Value = value; Print(); } }
    }
}
