import XCTest
import UIKit
@testable import OAFLIX

final class SpotlightInteractionTests: XCTestCase {
    @MainActor func testPassThroughRealTargetAndGateContinue() throws {
        // Real native UIKit overlay and hit testing in a simulator window. No
        // backend session or network, and no debug bypass of app authentication.
        let window=UIWindow(frame:CGRect(x:0,y:0,width:390,height:844))
        let root=UIViewController()
        window.rootViewController=root
        window.isHidden=false
        defer {window.isHidden=true;window.rootViewController=nil}
        let host=try XCTUnwrap(root.view)
        host.frame=window.bounds
        let control=UIButton(type:.system)
        control.frame=CGRect(x:24,y:170,width:200,height:46)
        host.addSubview(control)
        let anchor=SpotlightAnchor.AnchorView(frame:control.bounds)
        control.addSubview(anchor)
        var advances=0
        var skips=0
        anchor.configure(active:true,completed:false,title:"1 of 2 · Practice",instruction:"Tap the real control.",
                         mandatory:true,skip:nil,close:{advances+=1})
        defer {anchor.removeOverlay()}
        let layer=try XCTUnwrap(host.subviews.last)
        XCTAssertFalse(layer === control)
        layer.frame=host.bounds
        layer.setNeedsLayout();layer.layoutIfNeeded()
        let target=control.convert(CGPoint(x:50,y:20),to:layer)
        XCTAssertNil(layer.hitTest(target,with:nil),"The real underlying control must receive the normal tap")
        XCTAssertNotNil(layer.hitTest(CGPoint(x:6,y:6),with:nil),"The dimmed background must be blocked")
        func buttons(_ view:UIView)->[UIButton] {
            (view as? UIButton).map{[$0]} ?? view.subviews.flatMap(buttons)
        }
        XCTAssertFalse(buttons(layer).contains{!$0.isHidden && $0.currentTitle=="Continue"})
        XCTAssertFalse(buttons(layer).contains{!$0.isHidden && $0.currentTitle=="Skip walkthrough"})
        anchor.configure(active:true,completed:true,title:"1 of 2 · Practice",instruction:"Tap the real control.",
                         mandatory:true,skip:nil,close:{advances+=1})
        layer.setNeedsLayout();layer.layoutIfNeeded()
        let next=try XCTUnwrap(buttons(layer).first{!$0.isHidden && $0.currentTitle=="Continue"})
        XCTAssertNotNil(layer.hitTest(target,with:nil))
        next.sendActions(for:.touchUpInside)
        XCTAssertEqual(advances,1)
        anchor.configure(active:true,completed:false,title:"Optional",instruction:"Tap the real control.",
                         mandatory:false,skip:{skips+=1},close:{advances+=1})
        let skip=try XCTUnwrap(buttons(layer).first{!$0.isHidden && $0.currentTitle=="Skip walkthrough"})
        skip.sendActions(for:.touchUpInside)
        XCTAssertEqual(skips,1);XCTAssertEqual(advances,1)
        anchor.configure(active:false,completed:false,title:"",instruction:"",mandatory:true,skip:nil,close:{})
        XCTAssertNil(layer.superview)
    }
}
