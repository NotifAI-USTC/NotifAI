<template>
  <section class="settings-panel privacy-notice">
    <h2>隐私与数据管理</h2>
    <p>在共用设备上，退出账号后还请检查本机记录、下载文件和推送授权。</p>
    <details>
      <summary>哪些数据留在本机？</summary>
      <p>
        游客偏好、已读记录、外观、待办、备注和自定提醒保存在当前浏览器。搜索历史、来源目录和通知缓存由此浏览器的游客和账号共用。联网搜索时，关键词和筛选条件会发给服务端查询。
      </p>
      <p>
        可在「我的收藏」管理离线正文，在「待办」删除个人事项。清除浏览器的本站数据会丢失未同步的本机内容，也可能使你退出登录。
      </p>
    </details>
    <details>
      <summary>登录后会同步什么？</summary>
      <p>
        订阅、屏蔽词、收藏、收藏夹、标签和置顶随账号同步。游客偏好不会自动合并。校园身份偏好、星标来源和保存的搜索需另行开启校园偏好同步。
      </p>
      <p>
        登录并载入云端设置后，在「账号与同步」展开「隐私与账号数据」，可导出账号数据、清理记录、管理会话或删除本人账号。导出文件请妥善保管。
      </p>
    </details>
    <details>
      <summary>AI 摘要和个性化推荐如何工作？</summary>
      <p>
        服务端分析公开通知，提供摘要、分类和日期。AI 可能遗漏条件或误读时间，办理前请核对官方原文。
      </p>
      <p>
        个性化推荐需主动开启，依据订阅、收藏和兴趣反馈，不使用点击或已读记录。在「隐私与个性化」关闭推荐可清除推荐反馈。
      </p>
    </details>
    <details>
      <summary>如何撤回通知和日历授权？</summary>
      <p>
        开启后台推送会将设备订阅信息、名称和推送偏好提交给服务端。请在「通知设置」取消设备订阅，在浏览器网站设置中撤回通知权限。
      </p>
      <p>
        公开订阅链接可能含有搜索词。私有日历链接请勿转发，在「智能订阅」撤销后，还需从日历客户端移除旧副本。
      </p>
    </details>
    <details>
      <summary>纠错内容会发给谁？</summary>
      <p>
        在通知详情提交问题时，通知标识、版本、问题类型和补充说明会交给维护人员审核。请勿填写学号、联系方式或私密链接。
      </p>
      <p>
        登录后通过「通知纠错」提交的记录与账号关联，可查看审核状态。匿名提交若有撤回回执，请在关闭标签页前使用，浏览器仅在当前会话保存凭证。
      </p>
    </details>
  </section>
</template>

<style scoped>
@layer notifai-components {
  .privacy-notice {
    padding: var(--inset);
    overflow-wrap: anywhere;
    line-height: 1.65;
  }
  h2 {
    font-size: 1.125rem;
    font-weight: 700;
  }
  summary {
    padding-block: 0.75rem;
    cursor: pointer;
    font-weight: 550;
  }
  details + details {
    border-block-start: var(--panel-line);
  }
  p {
    margin-block: 0.4rem 0.75rem;
    font-size: 0.875rem;
    color: var(--muted-ink);
  }
}
</style>
