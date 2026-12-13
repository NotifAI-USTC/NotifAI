import { h, type FunctionalComponent } from 'vue'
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
      class: 'bg-surface rounded-lg pa-4 border text-body-medium',
      style: { overflowWrap: 'anywhere' },
    },
    [
      h('div', { class: 'd-flex flex-wrap align-center ga-3 mb-2' }, [
        h(
          RouterLink,
          {
            to: { path: '/discover', query: { sourceId: hit.sourceId } },
            class: 'text-primary-darken-1',
          },
          () => hit.source,
        ),
        '发布：' + (hit.publishDate || '未知'),
        hit.deadline && h('strong', { class: 'text-secondary' }, '截止：' + hit.deadline),
        hit.originUrl &&
          h(
            'a',
            {
              href: hit.originUrl,
              target: '_blank',
              rel: 'noopener noreferrer',
              class: 'text-primary-darken-1 ms-auto',
            },
            '官网原文',
          ),
      ]),
      current
        ? h('strong', '本条 · ' + hit.title)
        : h(
            RouterLink,
            { to: '/detail/' + hit.id, class: 'text-title-medium text-on-surface' },
            () => hit.title,
          ),
      tags.length || hit.targetAudience
        ? h('p', { class: 'mt-2' }, [
            tags.join(' · '),
            hit.targetAudience && '　对象：' + hit.targetAudience,
          ])
        : null,
      hit.matchSnippet &&
        h('p', { class: 'mt-3' }, [
          h('strong', (labels.get(hit.matchField) || hit.matchField || '摘录') + '：'),
          hit.matchSnippet,
        ]),
      hit.places.length ? h('p', { class: 'mt-2' }, '提及：' + hit.places.join('、')) : null,
      h(
        'p',
        { class: 'text-body-small text-on-surface-variant mt-2' },
        [...hit.reasons, ranked ? '排序分 ' + hit.score : ''].filter(Boolean).join(' · '),
      ),
    ],
  )
}
