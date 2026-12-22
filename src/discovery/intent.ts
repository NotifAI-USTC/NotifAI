/** Private searches never go through discovery, even when sentence parsing is disabled. */
export function isPersonalQuery(q: string): boolean {
  return /我的?收藏|收藏[过的了夹]|已收藏|待办|未办理|未办完|未完成|还(?:没有?|未)办|本机备注|私密备注|个人搜索/u.test(
    q.replace(/\s+/gu, ''),
  )
}

/** Let ordinary keywords stay in the Home feed; the server resolves dates in Beijing. */
export function isIntentQuery(q: string): boolean {
  return /今[天晚早日年]|明[天晚早日年]|后天|去年|上年|[上下本这]个?(?:周|星期|礼拜|月)|(?:周|星期|礼拜)[一二三四五六日天末]|最近|近期|(?:未来|过去|接下来).{1,5}[天日周月]|[上中下]午|凌晨|早上|傍晚|晚上|\d{1,2}[:：月]|[\d一二三四五六七八九十两]点|\d{4}(?:年|-\d\d-\d\d)|截止|截至|到期|ddl|[东西南北中]校?区|高新(?:校)?区|先研院|最好|仅限|申请中|(?:可以|还能|还可|正在|报名|即将|快要).{0,6}(?:申请|报名|参加)|(?:本科生|研究生|新生|博士生|硕士生).+|(?:讲座|报告会|活动|社团|演出|展览|研讨会)/iu.test(
    q.trim(),
  )
}
