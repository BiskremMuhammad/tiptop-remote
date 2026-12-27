using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;

namespace Tiptop;

/// What lies behind a question or a page that asks something. Until that is answered, neither the keyboard nor a screen reader gets there.
sealed partial class Cover : UserControl
{
    bool isCovered;

    public Cover(UIElement content)
    {
        Content = content;
        // Also when the button that had the keyboard was turned off, and Windows looks for another one.
        GettingFocus += (_, e) =>
        {
            if (Ui.InFront is not Panel front) return;
            if (front.Children.FirstOrDefault() is not FrameworkElement { IsLoaded: true } asks || !e.TrySetNewFocusedElement(asks)) e.TryCancel();
        };
    }

    public bool IsCovered
    {
        get => isCovered;
        set
        {
            if (isCovered == value) return;
            isCovered = value;
            if (AutomationPeer.ListenerExists(AutomationEvents.StructureChanged) && FrameworkElementAutomationPeer.FromElement(this) is { } peer)
                peer.RaiseStructureChangedEvent(AutomationStructureChangeType.ChildrenInvalidated, peer);
        }
    }

    protected override AutomationPeer OnCreateAutomationPeer() => new Peer(this);

    sealed partial class Peer(Cover owner) : FrameworkElementAutomationPeer(owner)
    {
        readonly Cover cover = owner;
        protected override IList<AutomationPeer> GetChildrenCore() => cover.isCovered ? null! : base.GetChildrenCore();
    }
}
