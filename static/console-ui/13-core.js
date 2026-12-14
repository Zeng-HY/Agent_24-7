  window.consoleUI = {
    isDesktop,
    openNewStage,
    showChatStage,
    syncActiveHeader,
    syncActiveRowHighlight,
    openGroupDialog,
    collapseAllGroups,
    getLayout: () => layout,
    mutateLayout,
    onConversationActivated() {
      if (!isDesktop()) return;
      if (pendingNewGroupId && cur && cur.app && cur.id && !window.newChatUI?.isPreview?.(cur)) {
        const gid = pendingNewGroupId;
        pendingNewGroupId = '';
        syncNewGroupTargetBadge();
        mutateLayout({
          action: 'move_item',
          key: cur.app + ':' + cur.id,
          target_kind: 'group',
          target_id: gid,
          index: 0,
          meta: convMetaFor(cur),
        });
      }
      showChatStage();
      window.readingUI?.loadList?.(false, true);
    },
  };

  syncLayoutMode();
}

if (window.pageParts) pageParts.initialize('consoleUI', ['newChatUI', 'navigationUI', 'readingUI', 'interactionUI'], initializeConsoleUI);
else initializeConsoleUI();
