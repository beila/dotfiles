module XMonadConfig.Hooks (
    followToCurrentWorkspace,
    floatZoomJoinPopupHook,
    fullscreenStartupHook,
    isOsdIdentity,
    raiseFocused,
    raiseOsdOnLockHook,
    raiseOsdWindows,
    rescueOffscreenHook,
    rootPropertyStartupHook,
    stripZoomFullscreenHook,
    trackOsdWindowsHook,
) where

import Control.Monad (filterM, forM_, join, unless, when)
import Data.Bits ((.|.))
import qualified Data.Map as M
import Data.Maybe (fromMaybe, maybeToList)
import Data.Monoid (All (..))
import qualified Data.Set as S
import XMonad
import qualified XMonad.StackSet as W
import qualified XMonad.Util.ExtensibleState as XS
import qualified XMonadConfig.Constants as C
import qualified XMonadConfig.Monitors as Monitors
import qualified XMonadConfig.Stacking as Stacking
import qualified XMonadConfig.WindowRules as WindowRules

followToCurrentWorkspace :: Query Bool -> X ()
followToCurrentWorkspace query = withWindowSet $ \stackSet -> do
    let currentWorkspace = W.tag . W.workspace . W.current $ stackSet
        currentWindows = W.integrate' . W.stack . W.workspace . W.current $ stackSet
    matches <- filterM (runQuery query) (W.allWindows stackSet)
    forM_ matches $ \window ->
        unless (window `elem` currentWindows) $
            windows $
                W.shiftWin currentWorkspace window

rescueOffscreenHook :: Event -> X All
rescueOffscreenHook ConfigureEvent{ev_window = window, ev_x = x, ev_y = y, ev_width = width, ev_height = height} = do
    screens <- withWindowSet $ return . W.screens
    let rectangles = map (screenRect . W.screenDetail) screens
    when
        ( Monitors.shouldRescueOffscreen
            rectangles
            (fromIntegral x)
            (fromIntegral y)
            (fromIntegral width)
            (fromIntegral height)
        )
        $ withWindowSet
        $ \stackSet ->
            when (M.member window $ W.floating stackSet) $
                windows $
                    W.float window (W.RationalRect 0.1 0.1 0.5 0.5)
    return (All True)
rescueOffscreenHook _ = return (All True)

stripZoomFullscreenHook :: Event -> X All
stripZoomFullscreenHook PropertyEvent{ev_window = window, ev_atom = changedAtom} = do
    wmState <- getAtom "_NET_WM_STATE"
    netName <- getAtom "_NET_WM_NAME"
    when (changedAtom == wmState || changedAtom == netName || changedAtom == wM_NAME) $ do
        windowClass <- runQuery className window
        windowTitle <- runQuery title window
        when (windowClass == "zoom" && windowTitle == "Meeting") $ do
            fullscreen <- getAtom "_NET_WM_STATE_FULLSCREEN"
            atom <- getAtom "ATOM"
            withDisplay $ \display -> io $ do
                currentState <- fromMaybe [] <$> getWindowProperty32 display wmState window
                let updatedState = filter (/= fromIntegral fullscreen) currentState
                when (updatedState /= currentState) $
                    changeProperty32 display window wmState atom propModeReplace updatedState
            windows $ W.sink window
    return (All True)
stripZoomFullscreenHook _ = return (All True)

floatZoomJoinPopupHook :: Event -> X All
floatZoomJoinPopupHook PropertyEvent{ev_window = window, ev_atom = changedAtom} = do
    wmState <- getAtom "_NET_WM_STATE"
    netName <- getAtom "_NET_WM_NAME"
    when
        ( changedAtom == wmState
            || changedAtom == netName
            || changedAtom == wM_NAME
            || changedAtom == wM_CLASS
        )
        $ do
            isJoinPopup <- runQuery WindowRules.zoomJoinPopupQuery window
            when isJoinPopup $ do
                windows $ W.shiftWin C.meetingWorkspace window
                float window
                windows $ WindowRules.unfocusWindow window
    return (All True)
floatZoomJoinPopupHook _ = return (All True)

newtype LastFocused = LastFocused Window
    deriving (Typeable)

instance ExtensionClass LastFocused where
    initialValue = LastFocused 0

raiseFocused :: X ()
raiseFocused = withFocused $ \window -> do
    LastFocused previous <- XS.get
    when (window /= previous) $ do
        locked <- screenLocked
        unless locked $ do
            XS.put (LastFocused window)
            floats <- gets (W.floating . windowset)
            isFirefox <- runQuery (className =? "firefox") window
            when (Stacking.shouldRaiseFocused (M.member window floats) isFirefox) $ do
                withDisplay $ \display -> io $ do
                    raiseWindow display window
                    mapM_ (raiseWindow display) (M.keys floats)
                isMouseFocused <- asks mouseFocused
                unless isMouseFocused $ clearEvents enterWindowMask

isOsdIdentity :: String -> String -> Bool
isOsdIdentity _resourceName resourceClass = resourceClass == "osd"

-- Nothing means that no root scan occurred after the start or restart of XMonad.
newtype OsdWindows = OsdWindows (Maybe (S.Set Window))
    deriving (Typeable)

instance ExtensionClass OsdWindows where
    initialValue = OsdWindows Nothing

isOsdWindow :: Display -> Window -> IO Bool
isOsdWindow display window = do
    hint <- getClassHint display window
    return $ isOsdIdentity (resName hint) (resClass hint)

-- The logHook runs on each title change of a managed window.
-- A WM_CLASS round trip for each root child at that rate blocks key events.
-- Thus, classify windows one time when they map, and keep the result.
knownOsdWindows :: X (S.Set Window)
knownOsdWindows = do
    OsdWindows cached <- XS.get
    case cached of
        Just osds -> return osds
        Nothing -> do
            root <- asks theRoot
            osds <- withDisplay $ \display -> io $ do
                (_, _, children) <- queryTree display root
                S.fromList <$> filterM (isOsdWindow display) children
            XS.put (OsdWindows (Just osds))
            return osds

forgetOsdWindow :: Window -> X All
forgetOsdWindow window = do
    XS.modify $ \(OsdWindows cached) -> OsdWindows (S.delete window <$> cached)
    return (All True)

-- Put this hook before raiseOsdOnLockHook, which reads the set on MapNotify.
trackOsdWindowsHook :: Event -> X All
trackOsdWindowsHook MapNotifyEvent{ev_window = window} = do
    osds <- knownOsdWindows
    isOsd <- withDisplay $ \display -> io $ isOsdWindow display window
    when isOsd $ XS.put (OsdWindows (Just (S.insert window osds)))
    return (All True)
trackOsdWindowsHook UnmapEvent{ev_window = window} = forgetOsdWindow window
trackOsdWindowsHook DestroyWindowEvent{ev_window = window} = forgetOsdWindow window
trackOsdWindowsHook _ = return (All True)

raiseOsdWindows :: X ()
raiseOsdWindows = do
    osds <- knownOsdWindows
    withDisplay $ \display -> io $ mapM_ (raiseWindow display) (S.toList osds)

screenLocked :: X Bool
screenLocked = do
    root <- asks theRoot
    atom <- getAtom "_XMONAD_SCREEN_LOCKED"
    withDisplay $ \display ->
        maybe False (elem 1) <$> io (getWindowProperty32 display atom root)

raiseOsdOnLockHook :: Event -> X All
raiseOsdOnLockHook event = do
    shouldCheck <- case event of
        MapNotifyEvent{} -> return True
        PropertyEvent{ev_window = window, ev_atom = atom} -> do
            root <- asks theRoot
            lockState <- getAtom "_XMONAD_SCREEN_LOCKED"
            return $ window == root && atom == lockState
        _ -> return False
    when shouldCheck $ do
        locked <- screenLocked
        when locked raiseOsdWindows
    return (All True)

rootPropertyStartupHook :: X ()
rootPropertyStartupHook = withDisplay $ \display -> do
    root <- asks theRoot
    attributes <- io $ getWindowAttributes display root
    io $ selectInput display root (wa_your_event_mask attributes .|. propertyChangeMask)

fullscreenStartupHook :: X ()
fullscreenStartupHook = withDisplay $ \display -> do
    root <- asks theRoot
    supported <- getAtom "_NET_SUPPORTED"
    atom <- getAtom "ATOM"
    fullscreen <- getAtom "_NET_WM_STATE_FULLSCREEN"
    io $ do
        advertised <- join . maybeToList <$> getWindowProperty32 display supported root
        unless (fromIntegral fullscreen `elem` advertised) $
            changeProperty32 display root supported atom propModeAppend [fromIntegral fullscreen]
