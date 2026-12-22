<script setup lang="ts">
import { ref, computed } from 'vue'
import { mdiBookmarkRemoveOutline } from '@mdi/js'
import { USER_FOLDER_LIMIT, useUserSettingsStore } from '../stores/userSettings'
import type { NoticeItem } from '../types/notice'
import AppBanner from './AppBanner.vue'

const props = defineProps<{
  notice?: NoticeItem
  mode: 'select' | 'manage' | 'move'
  count?: number
}>()

const emit = defineEmits<{
  close: []
  select: [folderId: string]
  remove: []
}>()

const store = useUserSettingsStore()
const showNewFolder = ref(false)
const newFolderName = ref('')
const editingFolder = ref<string | null>(null)
const editName = ref('')
const folderError = ref('')
const pendingDelete = ref('')
const title = computed(() =>
  props.mode === 'move'
    ? `移动 ${props.count} 条收藏到`
    : props.mode === 'select'
      ? '选择收藏夹'
      : '管理收藏夹',
)

const currentFolder = computed(() => {
  if (props.notice) {
    return Object.hasOwn(store.starredFolderMap, props.notice.id)
      ? store.starredFolderMap[props.notice.id]
      : 'default'
  }
  return 'default'
})

const isNoticeStarred = computed(
  () => props.notice !== undefined && store.isStarred(props.notice.id),
)

function selectFolder(folderId: string) {
  if (props.mode === 'manage') return
  if (props.mode === 'select') {
    if (!props.notice) return
    store.moveToFolder(props.notice.id, folderId)
    if (store.persistenceError && (!isNoticeStarred.value || currentFolder.value !== folderId)) {
      folderError.value = store.persistenceError
      return
    }
  }
  emit('select', folderId)
  emit('close')
}

function removeFavorite() {
  if (props.mode !== 'select' || !isNoticeStarred.value) return
  emit('close')
  emit('remove')
}

function createFolder() {
  const name = newFolderName.value.trim()
  if (!name) return

  const folder = store.addFolder(name, '$folder')
  if (!folder) {
    folderError.value = store.persistenceError || `最多只能创建 ${USER_FOLDER_LIMIT} 个收藏夹`
    return
  }

  folderError.value = ''
  newFolderName.value = ''
  showNewFolder.value = false
}

function openNewFolder() {
  folderError.value = ''
  showNewFolder.value = true
}

function startEdit(folderId: string, name: string) {
  editingFolder.value = folderId
  editName.value = name
}

function saveEdit() {
  if (editingFolder.value && editName.value.trim()) {
    store.renameFolder(editingFolder.value, editName.value.trim())
    editingFolder.value = null
  }
}

function deleteFolder(folderId: string) {
  store.removeFolder(folderId)
  pendingDelete.value = ''
}
</script>

<template>
  <v-dialog
    :model-value="true"
    :aria-label="title"
    @update:model-value="emit('close')"
    max-width="400"
    scrollable
  >
    <v-card>
      <v-card-title class="d-flex align-center justify-space-between">
        <span>{{ title }}</span>
        <v-btn
          icon
          variant="text"
          size="small"
          aria-label="关闭收藏夹对话框"
          @click="emit('close')"
        >
          <v-icon>$close</v-icon>
        </v-btn>
      </v-card-title>
      <v-divider />

      <v-card-text>
        <AppBanner v-if="folderError" type="error" variant="tonal" density="compact" role="alert">
          {{ folderError }}
        </AppBanner>
        <v-list>
          <v-list-item
            v-for="folder in store.folders"
            :key="folder.id"
            :prepend-icon="folder.icon"
            :active="mode === 'select' && currentFolder === folder.id"
            :link="mode !== 'manage'"
            @click="selectFolder(folder.id)"
          >
            <template v-if="pendingDelete === folder.id" #default>
              <div role="alert">删除“{{ folder.name }}”？收藏将移回默认收藏夹。</div>
              <v-btn variant="text" @click.stop="pendingDelete = ''">取消</v-btn>
              <v-btn color="error" variant="text" @click.stop="deleteFolder(folder.id)"
                >确认删除</v-btn
              >
            </template>
            <template v-else-if="editingFolder === folder.id" #default>
              <v-text-field
                v-model="editName"
                label="新收藏夹名称"
                maxlength="100"
                density="compact"
                hide-details
                autofocus
                @keyup.enter="saveEdit"
                @blur="saveEdit"
              />
            </template>
            <template v-else #default>
              <v-list-item-title>{{ folder.name }}</v-list-item-title>
              <v-list-item-subtitle>
                {{ store.getStarredInFolder(folder.id).length }} 条收藏
              </v-list-item-subtitle>
            </template>
            <template #append>
              <div
                v-if="mode === 'manage' && folder.id !== 'default' && pendingDelete !== folder.id"
                class="d-flex"
              >
                <v-btn
                  icon
                  variant="text"
                  size="small"
                  :aria-label="`重命名收藏夹 ${folder.name}`"
                  @click.stop="startEdit(folder.id, folder.name)"
                >
                  <v-icon size="small">$pencil</v-icon>
                </v-btn>
                <v-btn
                  icon
                  variant="text"
                  size="small"
                  color="error"
                  :aria-label="`删除收藏夹 ${folder.name}`"
                  @click.stop="pendingDelete = folder.id"
                >
                  <v-icon size="small">$delete</v-icon>
                </v-btn>
              </div>
              <v-icon v-else-if="mode === 'select' && currentFolder === folder.id" color="primary">
                $check
              </v-icon>
            </template>
          </v-list-item>
        </v-list>

        <!-- 新建收藏夹 -->
        <div v-if="showNewFolder" class="mt-4">
          <v-text-field
            v-model="newFolderName"
            autofocus
            maxlength="100"
            label="收藏夹名称"
            density="compact"
            hide-details
            @keyup.enter="createFolder"
          />
          <v-row density="compact" class="justify-end mt-2">
            <v-col cols="auto">
              <v-btn size="small" color="primary" @click="createFolder">创建</v-btn>
            </v-col>
          </v-row>
        </div>
      </v-card-text>

      <v-card-actions v-if="mode !== 'select' || isNoticeStarred">
        <v-btn
          v-if="mode === 'select' && isNoticeStarred"
          color="error"
          variant="text"
          :prepend-icon="mdiBookmarkRemoveOutline"
          @click="removeFavorite"
        >
          取消收藏
        </v-btn>
        <span
          v-if="mode === 'manage' && store.folders.length >= USER_FOLDER_LIMIT"
          class="text-body-small text-error px-2"
          role="status"
        >
          已达到 {{ USER_FOLDER_LIMIT }} 个收藏夹上限
        </span>
        <v-spacer />
        <v-btn
          v-if="mode !== 'select'"
          prepend-icon="$plus"
          :disabled="store.folders.length >= USER_FOLDER_LIMIT"
          @click="openNewFolder"
        >
          新建收藏夹
        </v-btn>
      </v-card-actions>
    </v-card>
  </v-dialog>
</template>
