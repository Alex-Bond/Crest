import type { Attachment } from "svelte/attachments";

import { SpecialKey } from "../core/SpecialKey";

/** Focus entry and return for floating surfaces, with Tab containment for modal surfaces. */
export class SurfaceFocus {
    // #region Static Variables

    private static readonly candidates =
        "a[href], button, input, select, textarea, iframe, embed, [tabindex], [contenteditable]";
    private static readonly open: HTMLElement[] = [];
    private static readonly visible = "visible";

    /** Whether a surface floats open, which answers Escape before what it floats over. */
    public static get isOpen(): boolean {
        return SurfaceFocus.open.some((element) => !element.inert);
    }

    // #endregion

    // #region Actions - Focus

    /** Whether this surface can answer Escape before another surface above it. */
    public static isFront(element: HTMLElement): boolean {
        return SurfaceFocus.open.at(-1) === element && !element.ownerDocument.querySelector('[role="menu"]:focus');
    }

    /** Whether a surface floats over the one `selector` names, and answers Escape first. */
    public static isOver(selector: string): boolean {
        const front = SurfaceFocus.open.findLast((element) => !element.inert);
        return front !== undefined && !front.matches(selector);
    }

    /** Holds focus for the mounted surface and returns it to the invoking control on dismissal. */
    public static hold(
        modal: boolean,
        initial?: string,
        invoker?: HTMLElement | null,
        companion?: () => HTMLElement | null,
    ): Attachment<HTMLElement> {
        return (element) => {
            const host = element.ownerDocument;
            const previous = invoker ?? host.activeElement;
            SurfaceFocus.open.push(element);
            // Some surfaces render their controls in a separate overlay.
            const contains = (target: Node | null): boolean =>
                element.contains(target) || !!companion?.()?.contains(target);
            const focusInitial = (): void => {
                if (!element.isConnected || contains(host.activeElement)) return;
                const target = initial ? element.querySelector<HTMLElement>(initial) : null;
                (target ?? element).focus({ preventScroll: true });
                if (target instanceof HTMLInputElement && target.hasAttribute("data-autofocus")) target.select();
            };
            const contain = (event: FocusEvent): void => {
                if (!SurfaceFocus.isFront(element) || !(event.target instanceof Element)) return;
                if (!contains(event.target) && !event.target.closest('[role="menu"]')) focusInitial();
            };
            const cycle = (event: KeyboardEvent): void => {
                if (event.defaultPrevented || !SpecialKey.tab.matches(event) || !SurfaceFocus.isFront(element)) return;
                const other = companion?.();
                const roots = other ? [element, other] : [element];
                const items = roots
                    .flatMap((root) => [...root.querySelectorAll<HTMLElement>(SurfaceFocus.candidates)])
                    .filter(
                        (item) =>
                            item.tabIndex >= 0 &&
                            !item.matches(":disabled") &&
                            !item.closest("[inert], [aria-hidden=true]") &&
                            item.getClientRects().length > 0 &&
                            getComputedStyle(item).visibility === SurfaceFocus.visible,
                    );
                const index = items.indexOf(host.activeElement as HTMLElement);
                const adjacent = index >= 0 ? items[index + (event.shiftKey ? -1 : 1)] : undefined;
                if (adjacent && !other) return;
                event.preventDefault();
                const next = adjacent ?? (event.shiftKey ? items.at(-1) : items[0]);
                (next ?? element).focus({ preventScroll: true });
            };
            const keyboard = companion ? host.documentElement : element;
            if (modal) {
                host.addEventListener("focusin", contain);
                keyboard.addEventListener("keydown", cycle);
            }
            queueMicrotask(() => {
                if (SurfaceFocus.isFront(element)) focusInitial();
            });
            return () => {
                const index = SurfaceFocus.open.indexOf(element);
                SurfaceFocus.open.splice(index, 1);
                host.removeEventListener("focusin", contain);
                keyboard.removeEventListener("keydown", cycle);
                if (!(previous instanceof HTMLElement) || index !== SurfaceFocus.open.length) return;
                queueMicrotask(() => {
                    const active = host.activeElement;
                    if (previous.isConnected && (active === host.body || contains(active)))
                        previous.focus({ preventScroll: true });
                });
            };
        };
    }

    // #endregion
}
