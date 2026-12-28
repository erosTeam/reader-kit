/** Existing host chrome geometry, not a user setting or a reading policy.
 * Defaults retain the shared layout; a host restores its previously confirmed
 * layout explicitly instead of changing every application's toolbar.
 */
export interface ReaderChromeAppearance {
  bottomHeight: number
  sliderHeight: number
  controlsHeight: number
  controlsPadding: number
  columnSpacing: number
  topActionSpacing: number
  fixedCounterSides: boolean
  mediaActionsInMenu: boolean
  groupMoreActions?: boolean
  /** Hosts can opt into the native image and translation submenus. */
  compactMoreActions?: boolean
  submenuBackground?: ResourceColor
  resolveMoreMenuTextColor?: () => ResourceColor
  /** Remove only UI backdrop effects without changing page pixels or gesture regions. */
  disableControlBlur?: boolean
  resolveMenuOptions?: (options: MenuOptions) => MenuOptions
  /** Opt in to a native pressed-page preview and supply the host's popup material. */
  resolveImageContextMenuOptions?: (options: ContextMenuOptions) => ContextMenuOptions
  /** Style only the native card. ReaderSurface owns its content, buttons and dismissal. */
  applyInformationDialogSurface?: (options: AlertDialogParam) => void
  spreadControlsLeading: boolean
}

export const DEFAULT_READER_CHROME_APPEARANCE: ReaderChromeAppearance = {
  bottomHeight: 112, sliderHeight: 0, controlsHeight: 0, controlsPadding: 0,
  columnSpacing: 4, topActionSpacing: 0, fixedCounterSides: false, mediaActionsInMenu: false,
  spreadControlsLeading: false,
}
