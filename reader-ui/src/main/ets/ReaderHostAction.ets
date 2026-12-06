/** Optional label and colors provided by the host for a menu action. */
export class ReaderHostActionBadge {
  readonly label: string
  readonly textColor: ResourceColor
  readonly fillColor: ResourceColor

  constructor(label: string, textColor: ResourceColor, fillColor: ResourceColor) {
    this.label = label
    this.textColor = textColor
    this.fillColor = fillColor
  }
}

/**
 * A host-supplied overflow action. reader-kit renders and stale-guards it but
 * does not know which app service, account, cache or preference it controls.
 */
export class ReaderHostAction {
  id: string
  label: string
  enabled: boolean
  checked: boolean
  busy: boolean
  menuGroup: string
  readonly badge?: ReaderHostActionBadge

  constructor(id: string, label: string, enabled: boolean = true,
    checked: boolean = false, busy: boolean = false, menuGroup: string = '', badge?: ReaderHostActionBadge) {
    this.id = id
    this.label = label
    this.enabled = enabled
    this.checked = checked
    this.busy = busy
    this.menuGroup = menuGroup
    this.badge = badge
  }
}
