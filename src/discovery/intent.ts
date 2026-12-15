/** Let ordinary keywords stay in the Home feed; the server resolves dates in Beijing. */
export function isIntentQuery(q: string): boolean {
  return /今[天晚早日年]|明[天晚早日年]|后天|去年|上年|[上下本这]周|(?:周|星期|礼拜)[一二三四五六日天末]|最近|近期|[上下]午|晚上|\d{1,2}[:：月]|\d{4}年|[东西南北中]校?区|高新(?:校)?区|先研院|最好|仅限|申请中|(?:可以|还能|还可|正在|报名|即将|快要).{0,6}(?:申请|截止|报名|参加)|(?:本科生|研究生|新生|博士生|硕士生).+|(?:讲座|报告会|活动|社团|演出|展览|研讨会)/u.test(
    q.trim(),
  )
}
