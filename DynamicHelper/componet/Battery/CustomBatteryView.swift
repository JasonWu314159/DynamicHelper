//
//  CustomBatteryView.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/9/28.
//

import SwiftUI


struct CustomBatteryView: View {
    @Binding var level: CGFloat // 0.0 ~ 1.0
    @Binding var isCharge: Bool
    // Keep the main-page dimensions intact while allowing compact activities
    // to reuse exactly the same artwork and charge colors.
    var scale: CGFloat = 1

    var body: some View {
        ZStack(alignment: .leading) {

            Image(systemName: "battery.0")
                .resizable()
                .scaledToFit()
                .frame(width: 40 * scale, height: 12 * scale)
                .foregroundColor(.gray)
            RoundedRectangle(cornerRadius: 2 * scale)
                .fill(getColor())
                .frame(width: 18 * scale * min(max(level, 0), 1), height: 7 * scale)
                .padding(.leading, 9.5 * scale)
        }
        .padding(.horizontal,0)
        .overlay(
            RoundedRectangle(cornerRadius: 1 * scale)
                .fill(Color.black)
                .frame(width: 6 * scale, height: 10 * scale)
                .offset(x: 32 * scale, y: 0)
            , alignment: .trailing
        )
    }
    
    func getColor() -> Color {
        var color: Color = .white
        if level >= 0.8 {
            if(isCharge){
                color = .green
            }else{
                color = .white
            }
        } else if level < 0.2 {
            if(isCharge){
                color = .yellow
            }else{
                color = .red
            }
        }
        return color
    }
}
