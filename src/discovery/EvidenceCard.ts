import { h, type FunctionalComponent, type PropType } from 'vue'
import { RouterLink } from 'vue-router'
import { getNoticeCategoryName, getNoticeContentTypeName } from '../types/notice'
import type { Hit } from './api'

const labels = new Map(
  Object.entries({
    title: '标题',
    source: '来源',
    cleanContent: '正文',
    targetAudience: '适用对象',
    aiSummary: '摘要',
  }),
)

export const EvidenceCard: FunctionalComponent<{
  hit: Hit
  current?: boolean
  ranked?: boolean
}> = ({ hit, current, ranked }) => {
  const tags = hit.categories.map(getNoticeCategoryName)
  if (hit.contentType) tags.unshift(getNoticeContentTypeName(hit.contentType))
  return h(
    'article',
    {
      class: 'bg-surface border rounded-lg pa-4 text-body-medium',
      style: { overflowWrap: 'anywhere' },
    },
    [
      h('h3', { class: 'text-title-medium' }, [
        current
          ? h('strong', { 'aria-current': 'true' }, '本条 · ' + hit.title)
          : h(RouterLink, { to: '/detail/' + hit.id, class: 'text-on-surface' }, () => hit.title),
      ]),
      h('div', { class: 'd-flex flex-wrap align-center ga-2 mt-2 text-on-surface-variant' }, [
        h(
          RouterLink,
          {
            to: { path: '/discover', query: { sourceId: hit.sourceId } },
            class: 'text-primary-darken-1',
          },
          () => hit.source,
        ),
        h('span', '发布：' + (hit.publishDate || '未知')),
        hit.deadline &&
          h('strong', { class: 'text-secondary' }, [
            '截止：',
            h('time', { datetime: hit.deadline }, hit.deadline),
          ]),
        hit.originUrl &&
          h(
            'a',
            {
              href: hit.originUrl,
              target: '_blank',
              rel: 'noopener noreferrer',
              class: 'text-primary-darken-1 ms-auto',
              'aria-label': '官网原文：' + hit.title + '（新窗口）',
            },
            '官网原文',
          ),
      ]),
      tags.length > 0 &&
        h(
          'div',
          { class: 'd-flex flex-wrap ga-1 mt-2 text-label-medium' },
          tags.map((tag) => h('span', { class: 'bg-surface-variant rounded px-2 py-1' }, tag)),
        ),
      hit.targetAudience && h('p', { class: 'mt-2' }, '对象：' + hit.targetAudience),
      hit.matchSnippet &&
        h('p', { class: 'mt-3' }, [
          h('strong', (labels.get(hit.matchField) || hit.matchField || '摘录') + '：'),
          hit.matchSnippet,
        ]),
      hit.places.length ? h('p', { class: 'mt-2' }, '提及：' + hit.places.join('、')) : null,
      hit.reasons.length
        ? h('p', { class: 'text-body-small text-on-surface-variant mt-2' }, hit.reasons.join(' · '))
        : null,
      ranked &&
        h('details', { class: 'mt-2 text-body-small' }, [
          h('summary', '排序说明'),
          h('p', `排序分 ${hit.score}，仅用于本次检索。`),
        ]),
    ],
  )
}

EvidenceCard.props = {
  hit: { type: Object as PropType<Hit>, required: true },
  current: Boolean,
  ranked: Boolean,
}
