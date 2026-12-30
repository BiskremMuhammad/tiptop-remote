//! Several displays, see "Several displays" in PROTOCOL.md. This is the viewer's side.

use crate::message::Display;

/// What the viewer knows, and what it may send at the moment.
#[derive(Default)]
pub(crate) struct Choice {
    /// The last list. Empty: the host never sent one, so it knows only its main display.
    list: Vec<Display>,
    /// Asked for, and not on the screen yet.
    asked: Option<u32>,
    /// In the picture that the person sees.
    shown: Option<u32>,
    /// Where the last left or right click went. Keys go to a window there, or to the one that was active when the session began.
    clicked: Option<u32>,
    /// Only one display is left, so typing goes on with the next picture that shows it.
    is_alone: bool,
}

impl Choice {
    /// Any list ends the waiting.
    pub fn listed(&mut self, list: Vec<Display>) {
        self.is_alone &= list.len() == 1;
        (self.list, self.asked) = (list, None);
    }

    /// All but the one that is shown: the app has a picture of that.
    pub fn others(&self) -> Vec<u32> {
        let ids = self.list.iter().map(|one| one.id);
        ids.filter(|id| Some(*id) != self.shown).collect()
    }

    /// `false`: it isn't on the list.
    pub fn ask(&mut self, id: u32) -> bool {
        let is_there = self.list.iter().any(|one| one.id == id);
        if is_there {
            // Asking for the one that is shown ends a switch.
            self.asked = (self.shown != Some(id)).then_some(id);
        }
        is_there
    }

    /// The decoder took a picture. `is_alone`: its videoConfig came after a list with one display.
    pub fn taken(&mut self, display: Option<u32>, is_alone: bool) {
        if display.is_some() && self.shown.is_none() {
            (self.shown, self.clicked) = (display, display);
        }
        self.is_alone |= is_alone;
        if display == self.shown {
            self.settle();
        }
    }

    /// A picture of this display is on the screen.
    pub fn seen(&mut self, display: u32) {
        self.shown = Some(display);
        // It may be one that was asked for before the last one, or that the host chose. Then the waiting goes on.
        self.asked.take_if(|asked| *asked == display);
        self.settle();
    }

    fn settle(&mut self) {
        if std::mem::take(&mut self.is_alone) {
            self.clicked = self.shown;
        }
    }

    pub fn shown(&self) -> Option<u32> {
        self.shown
    }

    /// For a pointer, a scroll and a pressed button. `None`: don't send it, because another picture is about to come.
    pub fn place(&self) -> Option<Option<u32>> {
        self.asked.is_none().then(|| self.display())
    }

    /// What a message says about where it belongs. A host that sent no list gets nothing it doesn't know.
    pub fn display(&self) -> Option<u32> {
        self.shown.filter(|_| !self.list.is_empty())
    }

    /// A left or right button was pressed there.
    pub fn click(&mut self) {
        self.clicked = self.shown;
    }

    /// Pressed keys and text go nowhere until a click, because the window that gets them may be on a display one doesn't see.
    pub fn typing_waits(&self) -> bool {
        self.clicked != self.shown
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn list(ids: &[u32]) -> Vec<Display> {
        let one = |id: &u32| Display {
            id: *id,
            x: 0,
            y: 0,
            width: 640,
            height: 360,
        };
        ids.iter().map(one).collect()
    }

    fn begun(ids: &[u32]) -> Choice {
        let mut choice = Choice::default();
        choice.listed(list(ids));
        choice.taken(Some(ids[0]), ids.len() == 1);
        choice
    }

    #[test]
    fn a_host_without_a_list_hears_nothing_new() {
        let mut choice = Choice::default();
        choice.taken(None, false);
        assert_eq!(choice.place(), Some(None));
        assert!(!choice.ask(1) && !choice.typing_waits());
        // Not even when its videoConfig said one.
        choice.taken(Some(1), false);
        assert_eq!(choice.place(), Some(None));
    }

    #[test]
    fn nothing_is_clicked_between_asking_and_seeing() {
        let mut choice = begun(&[1, 2]);
        assert_eq!(choice.place(), Some(Some(1)));
        assert!(!choice.ask(3) && choice.place().is_some());
        assert!(choice.ask(2) && choice.place().is_none());
        // Decoded isn't seen.
        choice.taken(Some(2), false);
        assert!(choice.place().is_none() && choice.display() == Some(1) && !choice.typing_waits());
        choice.seen(2);
        assert_eq!(choice.place(), Some(Some(2)));
        assert!(choice.typing_waits());
        choice.click();
        assert!(!choice.typing_waits());
    }

    #[test]
    fn waiting_ends_with_a_list_or_with_the_old_display() {
        let mut choice = begun(&[1, 2]);
        choice.ask(2);
        choice.listed(list(&[1, 2]));
        assert_eq!(choice.place(), Some(Some(1)));
        choice.ask(2);
        assert!(choice.ask(1));
        assert_eq!(choice.place(), Some(Some(1)));
        // It comes after all.
        choice.taken(Some(2), false);
        choice.seen(2);
        assert_eq!(choice.place(), Some(Some(2)));
    }

    #[test]
    fn asking_twice_quickly_waits_for_the_last_one() {
        let mut choice = begun(&[1, 2, 3]);
        assert!(choice.ask(2) && choice.ask(3));
        choice.taken(Some(2), false);
        choice.seen(2);
        // The host is on its way to 3 and would ignore a click.
        assert!(choice.shown() == Some(2) && choice.place().is_none());
        choice.taken(Some(3), false);
        choice.seen(3);
        assert_eq!(choice.place(), Some(Some(3)));
        assert!(choice.typing_waits());
        // Or the last one can't be shown.
        assert!(choice.ask(1) && choice.ask(2));
        choice.seen(1);
        assert!(choice.place().is_none());
        choice.listed(list(&[1, 2, 3]));
        assert_eq!(choice.place(), Some(Some(1)));
    }

    #[test]
    fn going_back_to_the_last_click_needs_none() {
        let mut choice = begun(&[1, 2]);
        choice.ask(2);
        choice.seen(2);
        assert!(choice.typing_waits());
        choice.ask(1);
        choice.seen(1);
        assert!(!choice.typing_waits());
    }

    #[test]
    fn with_one_display_left_typing_goes_on_with_its_picture() {
        let mut choice = begun(&[1, 2]);
        choice.ask(2);
        choice.seen(2);
        choice.listed(list(&[2]));
        // One from before the list.
        choice.taken(Some(2), false);
        assert!(choice.typing_waits());
        choice.taken(Some(2), true);
        assert!(!choice.typing_waits());

        // The one that was shown is gone, and the host changes by itself.
        let mut choice = begun(&[1, 2]);
        choice.listed(list(&[2]));
        choice.taken(Some(2), true);
        assert_eq!(choice.display(), Some(1));
        choice.seen(2);
        assert!(choice.display() == Some(2) && !choice.typing_waits());
    }
}
