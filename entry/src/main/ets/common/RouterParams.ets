/**
 * router.pushUrl 的参数对象类型。
 * ArkTS 严格模式禁止匿名对象字面量（arkts-no-untyped-obj-literals），
 * 因此统一用该 class 承载页面跳转参数。
 */
export class PageParams {
  bookUrl: string = '';
  startIndex: string = '';
  origin: string = '';
  name: string = '';
  author: string = '';
  intro: string = '';
  coverUrl: string = '';
  kind: string = '';
  lastChapter: string = '';
}
